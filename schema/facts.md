# Facts format

The facts are everything libclang reports about the C and Objective-C API of
a set of frameworks. `apple-api extract` writes them as JSON, following
[`facts.schema.json`](facts.schema.json). They are generated from the SDK
installed on your machine and are **never committed**: they contain Apple's
API surface and change with every SDK.

```sh
apple-api extract --semantics semantics --output facts.json Foundation AppKit
```

One run parses one translation unit that `#import`s the requested
frameworks' headers (`<Name/Name.h>`, or the headers of the framework's
`umbrella` semantics entry). It includes everything those headers pull in,
from other frameworks and from `/usr/include` too.

## Layout

The top level has the run's provenance (`format`, `tool`, `clang`, `sdk`,
`target`, `api_notes`, `requested`, `imports`) and four arrays. Each element
is on its own line. A declaration's `methods`, `fields` and `constants` are
on their own indented lines, so the output diffs well between runs and SDKs.

Two runs on the same SDK and clang produce identical bytes, regardless of
the clang module cache.

## `files`

Every header a declaration comes from. `name` is include-style:

| Header | `name` |
|---|---|
| `…/AppKit.framework/Versions/C/Headers/NSWindow.h` | `AppKit/NSWindow.h` |
| `…/MacOSX.sdk/usr/include/objc/NSObject.h` | `objc/NSObject.h` |
| elsewhere (clang's own headers, other directories) | the absolute path |

`framework` is the innermost `X.framework` in the path. Attributing a
header to a different framework, as with `CFCGTypes.h` and CoreGraphics, is a
semantic decision, not a fact: a `header_owner` entry.

## `decls`

Top-level declarations in translation-unit order. The order is significant:
it is the order the headers declare things in.

**Identity and location:**
- Each declaration is identified by `usr`, clang's Unified Symbol
  Resolution. A declaration without one gets `anon:<file>:<line>:<column>`.
- `loc` is where it was **first seen**, for example an `@class` forward
  declaration.
- The data comes from the definition, if there is one; `def_loc` says where
  that is when it differs.

**Kinds:**
- **class:** `super` (superclass key), `protocols`, `methods`.
- **category:** `super` (the extended class), `protocols`, `methods`.
- **protocol:** `protocols` (the ones it extends), `methods`. Only
  definitions are recorded.
- **record:** `union`, `type` (for size and alignment), `fields`;
  `defined: false` without a definition.
- **enum:** `int_type`, `flag_enum` (`NS_OPTIONS` and similar), `constants`.
  Values are exact integers, signed or unsigned per the integer type, and may
  exceed 2^53, so JavaScript readers need BigInt-aware parsing.
- **typedef:** `type`, `underlying`.
- **function:** `result`, `params`, `variadic`, `inline`, and `mangled` when
  the symbol isn't `_name` (`__attribute__((overloadable))` functions). A
  parameter has `bounds` when the header annotates it with
  `__counted_by(n)`, `__sized_by(n)`, their `_or_null` forms or
  `__ended_by(p)`. These expand to nothing without `-fbounds-safety`, so they
  are read from the source text, as written. Only libc and kernel headers use
  them so far.
- **variable:** `type`, `storage`, and `value` for `static` variables with
  an integer initializer.

**Methods** have:
- `selector`, `class_method`, `optional`, `result`, `params`, `variadic`;
- `attrs`: attribute kinds such as `ns_returns_retained`;
- `swift_error`, the Swift error convention, recorded for methods whose last
  parameter is a pointer to an object pointer. It is `none` for
  `NS_SWIFT_NOTHROW`, or the argument of `__attribute__((swift_error(...)))`.
  libclang doesn't expose this attribute, so it is found in the source text:
  as the SDK's macro name or the attribute written out.

**Availability** (`avail`):
- `state` is for the target.
- `platforms` lists every platform clang reports, in its order, with
  `introduced`, `deprecated` and `obsoleted` versions.

## `nested`

Records and enums that aren't top-level declarations but are reachable from
a type: nested and anonymous structs and unions. Sorted by `usr`.

## `types`

A copy of libclang's type graph, **sugar included**: typedefs, attributed
types (nullability), macro-qualified types (`id foo API_AVAILABLE(...)`) and
elaborated types are their own nodes. Every field holds the result of the
libclang query of the same name, so a consumer can reproduce any decision
it would make with libclang.

- **IDs:** `t` followed by 16 hex digits, the SHA-256 of the node's content
  with its children referenced by ID. The same type has the same ID in every
  run and across SDKs as long as it doesn't change. Types that libclang keeps
  apart but are identical in every recorded field, such as types that only
  differ in ARC ownership qualifiers, share one entry.
- **Core fields:** `kind` is libclang's `CXTypeKind` by name; unknown kinds
  are written `kind_<n>`. `canonical` is absent when the type is canonical.
- **Kind-specific fields:**
  - attributed and macro-qualified types: `nullability`, and `modified`
    for the type the attribute applies to;
  - elaborated types: `named`;
  - pointer kinds: `pointee`;
  - typedefs: `typedef_name`, `decl`, `underlying`;
  - records, enums and ObjC interfaces: `decl` (a declaration key);
  - ObjC object types: `base`, `protocols`, `type_args`;
  - arrays, vectors and complex types: `element`, `count`;
  - function types: `result`, `params`, `variadic`. These also appear on
    sugar over a function type, as libclang reports them.
