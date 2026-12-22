# Constraint Matrix Analysis

## What Each Package Requires

This table shows the version constraints each package places on shared dependencies.

| Package (version)             | dream_errors | dream_uuid | gleam_erlang | gleam_json | gleam_otp | gleam_stdlib | gleam_time | opentelemetry_api | dream_quality | dream_snippets | dream_standards | dream_test | gleam_regexp | simplifile |
|-------------------------------|--------------|------------|--------------|------------|-----------|--------------|------------|-------------------|---------------|----------------|-----------------|------------|--------------|------------|
| dream_errors (2.0.0)          | -            | -          | -            | -          | -         | >= 1.0.0     | -          | -                 | -             | -              | -               | -          | -            | -          |
| dream_uuid (1.0.0)            | -            | -          | -            | -          | -         | >= 1.0.0     | -          | -                 | -             | -              | -               | -          | -            | -          |
| gleam_erlang (1.3.0)          | -            | -          | -            | -          | -         | >= 0.53.0    | -          | -                 | -             | -              | -               | -          | -            | -          |
| gleam_json (3.1.0)            | -            | -          | -            | -          | -         | >= 0.51.0    | -          | -                 | -             | -              | -               | -          | -            | -          |
| gleam_otp (1.2.0)             | -            | -          | >= 1.0.0     | -          | -         | >= 0.60.0    | -          | -                 | -             | -              | -               | -          | -            | -          |
| gleam_stdlib (1.0.5)          | -            | -          | -            | -          | -         | -            | -          | -                 | -             | -              | -               | -          | -            | -          |
| gleam_time (1.11.0)           | -            | -          | -            | -          | -         | >= 0.44.0    | -          | -                 | -             | -              | -               | -          | -            | -          |
| opentelemetry_api (1.5.1)     | -            | -          | -            | -          | -         | -            | -          | -                 | -             | -              | -               | -          | -            | -          |
| dream_quality (1.0.0) [dev]   | >= 2.0.0     | -          | -            | >= 3.0.0   | -         | >= 1.0.0     | -          | -                 | -             | -              | -               | -          | -            | >= 2.7.0   |
| dream_snippets (1.0.0) [dev]  | -            | -          | -            | -          | -         | >= 1.0.0     | -          | -                 | -             | -              | -               | -          | -            | >= 2.4.0   |
| dream_standards (1.0.0) [dev] | -            | -          | -            | -          | -         | >= 1.0.0     | -          | -                 | >= 1.0.0      | -              | -               | -          | -            | -          |
| dream_test (3.0.0) [dev]      | -            | -          | >= 1.0.0     | >= 3.0.2   | >= 1.1.0  | >= 0.60.0    | -          | -                 | -             | -              | -               | -          | >= 1.0.0     | -          |
| gleam_regexp (1.1.1) [dev]    | -            | -          | -            | -          | -         | >= 0.34.0    | -          | -                 | -             | -              | -               | -          | -            | -          |
| simplifile (2.7.0) [dev]      | -            | -          | -            | -          | -         | >= 0.34.0    | -          | -                 | -             | -              | -               | -          | -            | -          |

## Bottleneck Analysis

These packages are forcing the highest minimum versions:

- **dream_errors**: Minimum >= 2.0.0 (forced by: dream_quality)
- **gleam_erlang**: Minimum >= 1.0.0 (forced by: gleam_otp, dream_test)
- **gleam_json**: Minimum >= 3.0.2 (forced by: dream_test)
- **gleam_otp**: Minimum >= 1.1.0 (forced by: dream_test)
- **gleam_stdlib**: Minimum >= 1.0.0 (forced by: dream_errors, dream_uuid, dream_quality, dream_snippets, dream_standards)
- **dream_quality**: Minimum >= 1.0.0 (forced by: dream_standards)
- **gleam_regexp**: Minimum >= 1.0.0 (forced by: dream_test)
- **simplifile**: Minimum >= 2.7.0 (forced by: dream_quality)



## Interpretation

- If you want to support older versions of a dependency, you need to also
  support older versions of the packages that force it higher.
- Packages marked with `-` don't have a direct dependency on that column's package.
- Packages marked with `[dev]` are dev-dependencies.