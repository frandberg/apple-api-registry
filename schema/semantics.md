# Semantics format

Semantics are the hand-written knowledge about a framework's API that its
headers don't express reliably. They are the product of this repository:
reviewed, committed, and checked against the facts of every supported SDK.

One file per framework, `semantics/<Framework>.json` (`System.json` for
`/usr/include`), following [`semantics.schema.json`](semantics.schema.json).
`apple-api fmt` writes the canonical form: the file's fields on the first
line, then one entry per line with keys in a fixed order.

```json
{"$schema":"../schema/semantics.schema.json","format":1,"framework":"Metal","entries":[
{"kind":"option_field","type":"MTLResourceOptions","name":"storage_mode","prefix":"MTLResourceStorageMode","shift":4,"bits":4,"evidence":[{"header":"Metal/MTLResource.h","symbols":["MTLResourceStorageModeShift","MTLResourceStorageModeMask"]}]}
]}
```

Entries are keyed by names a person can write and check against the
headers: C names for types (the typedef or the tag name) and include names
for headers.

## Entry kinds

| kind | Fields | Meaning |
|---|---|---|
| `umbrella` | `headers` | The headers to import for the framework, which has no `<Name/Name.h>`. The only kind the extractor reads. |
| `header_owner` | `headers` | Declarations in these headers belong to this file's framework, not to the one the header is in. `CoreFoundation/CFCGTypes.h` declares `CGRect`, which is CoreGraphics API. |
| `option_field` | `type`, `name`, `prefix`, `suffix`?, `only`?, `skip`?, `values_from`?, `shift`, `bits`, `evidence` | Bits `shift` to `shift + bits` of options type `type` hold one value, not separate flags. The values are the constants named `prefix…suffix` (of `values_from` if given), limited to `only` and without `skip`. |
| `plain_enum` | `type`, `evidence` | `type` is declared as options (`NS_OPTIONS`, `CF_OPTIONS`) but takes one value at a time. |

`?` marks optional fields.

### Evidence

`evidence` is required on `option_field` and `plain_enum`: a list of
`{"header", "symbols"}`, where a person can see that the entry is right.
Each symbol must be declared in the header (a type, function, variable,
enum constant or selector) or spelled in its text as an identifier, which
covers macros such as `MTLResourceStorageModeShift`. There are no
free-text notes: evidence is checked, prose isn't.

## Validation

```sh
apple-api validate --semantics semantics
```

extracts every framework that has a semantics file in one translation unit
(plus the headers named by `System.json`'s evidence), then checks each entry
against the facts. Problems are reported as `file: entries[i]: code: message`.
The codes are stable:

| Code | Problem |
|---|---|
| `json` | Not valid JSON, an unknown field, or a value of the wrong type. |
| `format` | An unsupported `format`. |
| `framework_name` | `framework` doesn't match the file name. |
| `unsupported_kind` | An unknown kind, or one the tool reading the file doesn't support. |
| `missing_field`, `extra_field` | A field the kind requires is missing, or one it doesn't take is present. |
| `bad_value` | An empty name or list, or bits outside 0..64. |
| `missing_evidence` | No evidence, or evidence without symbols. |
| `duplicate` | Two entries of the same kind for the same key, in any of the directories. |
| `conflict` | A type is both a `plain_enum` and has an `option_field`. |
| `unknown_header` | A header isn't among the parsed headers. |
| `unknown_type`, `unknown_values_from` | The type isn't an enum in the parsed headers. |
| `unknown_symbol` | An evidence symbol isn't declared or spelled in its header. |
| `unknown_constant` | `only` or `skip` names a constant the type doesn't have. |
| `wrong_owner` | The type is declared in a header that belongs to another framework. |
| `not_needed` | The entry changes nothing: a `plain_enum` or `option_field` type that isn't options, a `header_owner` header already in the framework, an `umbrella` that is `<Name/Name.h>`. |
| `bits_range` | The field doesn't fit in the type's integer. |
| `overlap` | Two fields of a type share bits. |
| `value_outside_field` | A value of the field has bits outside it; add it to `skip` or fix `shift` and `bits`. |
| `no_match` | No constant is a value of the field. |

## Rules

- `format` changes only for breaking changes. New entry kinds are not
  breaking, but a consumer must fail on kinds it doesn't support rather
  than ignore them (`Semantics.loadStrict` does this).
- Every entry must still hold for the SDK, or the validator fails. An entry
  that is no longer needed fails as well.
- Third parties can keep semantics for their own frameworks in their own
  directory, in the same format; tools take `--semantics DIR` more than once.
  A key may only be claimed once across all directories.
