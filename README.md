# apple-api-registry

Machine-readable knowledge about Apple's C and Objective-C APIs, for
generating bindings in any language: what [vk.xml](https://github.com/KhronosGroup/Vulkan-Docs)
is for Vulkan, but for frameworks whose only specification is their headers.

It has two layers:

- **Facts**: everything the headers say, extracted from the SDK on your
  machine by `apple-api extract` (libclang). Declarations, exact types
  including nullability and typedef sugar, enum values, struct layouts and
  availability. Generated locally and never committed, since they are
  Apple's API surface and change with every SDK. Format:
  [`schema/facts.md`](schema/facts.md).
- **Semantics**: what the headers don't say reliably, written by hand in
  `semantics/<Framework>.json`. For example, which bits of an option set
  form one enum field, or which pointer parameter is an array whose length
  is another parameter. This is the part worth sharing. Every entry is
  checked against the facts of the SDK. Format:
  [`schema/semantics.md`](schema/semantics.md).

## Usage

```sh
zig build                       # builds zig-out/bin/apple-api (needs Zig 0.17 and Xcode)
zig-out/bin/apple-api extract --semantics semantics --output facts.json Foundation AppKit
zig-out/bin/apple-api list-frameworks --semantics semantics
zig-out/bin/apple-api validate --semantics semantics   # check the semantics against the SDK
zig-out/bin/apple-api fmt semantics                    # canonical formatting (--check to only report)
zig-out/bin/apple-api review slices --semantics semantics --unreviewed AppKit   # pointer + length candidates
zig-out/bin/apple-api review options --semantics semantics --unreviewed AppKit  # options types to check
zig-out/bin/apple-api sweep --semantics semantics --repeat --exclusions validate/sweep.json --output sweep
zig build test                  # fixture, determinism and semantics tests
```

`sweep` extracts every framework in the SDK on its own, for arm64 and
x86_64, in separate processes, and fails on any that crashes, has clang
errors or (with `--repeat`) gives different facts twice. Frameworks that
can't parse are listed in [`validate/sweep.json`](validate/sweep.json) with a
reason (DriverKit's headers are C++; Tk needs X11's); an excluded framework
that becomes clean fails the sweep too. CI runs it nightly.

From a Zig build, depend on this package and run its `apple-api` artifact;
the `facts` module reads the facts JSON and the `semantics` module the
semantics (see `build.zig`).

## Status

macOS SDK only so far. The extractor covers every framework with headers in
the macOS 26.5 SDK, and consumers such as darwin-zig generate identical
bindings from its facts as from libclang directly. Semantics so far:
umbrella headers and header ownership; every options type in the SDK
reviewed (`option_field`, `plain_enum`, or `flags` for ordinary ones; see
`apple-api review options`); and pointer + length parameters (`slice`,
including `NSRange` lengths) for every candidate in Foundation, Metal and
CoreGraphics. `apple-api review slices --unreviewed Framework` lists what's
left elsewhere.

## Legal

This repository contains no Apple headers, documentation or SDK files. The
semantics name Apple's symbols; the facts, which contain the API surface,
are only ever generated locally. The test fixture headers are written for
this repository.
