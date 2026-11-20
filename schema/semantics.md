# Semantics format

Semantics are the hand-written knowledge about a framework's API that its
headers don't express reliably. They are the product of this repository:
reviewed, committed, and checked against the facts of every supported SDK.

One file per framework, `semantics/<Framework>.json` (`System.json` for
`/usr/include`), following [`semantics.schema.json`](semantics.schema.json):

```json
{"$schema":"../schema/semantics.schema.json","format":1,"framework":"IOKit","entries":[
{"kind":"umbrella","headers":["IOKit/IOKitLib.h"]}
]}
```

Entries are keyed by names a person can write and check against the
headers: C names for types and functions, `-[Class selector:]` for methods.

## Entry kinds

| kind | Fields | Meaning |
|---|---|---|
| `umbrella` | `headers` | The headers to import for the framework, which has no `<Name/Name.h>`. This is the only kind the extractor reads. |

More kinds (option-set bit fields, plain enums, header ownership, pointer +
length parameters) are being moved here from the darwin-zig overrides.

## Rules

- `format` changes only for breaking changes. New entry kinds are not
  breaking, but a consumer must fail on kinds it doesn't support rather
  than ignore them.
- Every entry must still hold for the SDK, or the validator fails. An entry
  that is no longer needed fails as well.
- Third parties can keep semantics for their own frameworks in their own
  directory, in the same format; tools take `--semantics DIR` more than once.
