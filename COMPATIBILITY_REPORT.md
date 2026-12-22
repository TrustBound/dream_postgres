# Dependency Compatibility Analysis Report

**Project**: `.`
**Generated**: 2026-12-22
**Duration**: 71m 53s

## Summary

| Metric              | Value                         |
|---------------------|-------------------------------|
| Packages analyzed   | 14                            |
| Full range found    | 14                            |
| Partial range found | 0                             |
| No range found      | 0                             |
| Skipped             | 0                             |
| Versions tested     | 314                           |
| Versions skipped    | 0 (below theoretical minimum) |

## Test Configuration

**Test commands**:
  - `gleam test`

**Include dev dependencies**: Yes
**Excluded packages**: None
**Resolve only**: No

## Combination Test Result: PASSED

All discovered minimum versions work together!

**Resolved versions at minimums**:

| Package           | Version |
|-------------------|---------|
| dream_errors      | 2.0.0   |
| dream_quality     | 1.0.0   |
| dream_snippets    | 1.0.0   |
| dream_standards   | 1.0.0   |
| dream_test        | 3.0.0   |
| dream_uuid        | 1.0.0   |
| gleam_erlang      | 1.1.0   |
| gleam_json        | 3.0.2   |
| gleam_otp         | 1.1.0   |
| gleam_regexp      | 1.0.0   |
| gleam_stdlib      | 1.0.0   |
| gleam_time        | 1.6.0   |
| opentelemetry_api | 1.5.0   |
| simplifile        | 2.7.0   |

## Quick Wins

No quick wins identified - your version constraints are already optimal!

## Recommended gleam.toml

Keep the runtime and development requirements in their respective sections of `gleam.toml`.

### Runtime dependencies <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/gleam.toml#L31-L39"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```toml
[dependencies]
gleam_stdlib = ">= 1.0.0 and < 2.0.0"
gleam_erlang = ">= 1.1.0 and < 2.0.0"
gleam_otp = ">= 1.1.0 and < 2.0.0"
gleam_json = ">= 3.0.2 and < 4.0.0"
gleam_time = ">= 1.6.0 and < 2.0.0"
opentelemetry_api = ">= 1.5.0 and < 2.0.0"
dream_errors = ">= 2.0.0 and < 3.0.0"
dream_uuid = ">= 1.0.0 and < 2.0.0"
```

### Development dependencies <a href="https://github.com/TrustBound/dream_postgres/blob/3.0.0/gleam.toml#L41-L47"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```toml
[dev-dependencies]
dream_test = ">= 3.0.0 and < 4.0.0"
dream_snippets = ">= 1.0.0 and < 2.0.0"
dream_quality = ">= 1.0.0 and < 2.0.0"
dream_standards = ">= 1.0.0 and < 2.0.0"
gleam_regexp = ">= 1.0.0 and < 2.0.0"
simplifile = ">= 2.7.0 and < 3.0.0"
```

## Bottleneck Analysis

These dependencies have version constraints forced by other packages:

- **dream_errors**: Minimum >= 2.0.0 (forced by: dream_quality)
- **gleam_erlang**: Minimum >= 1.0.0 (forced by: gleam_otp, dream_test)
- **gleam_json**: Minimum >= 3.0.2 (forced by: dream_test)
- **gleam_otp**: Minimum >= 1.1.0 (forced by: dream_test)
- **gleam_stdlib**: Minimum >= 1.0.0 (forced by: dream_errors, dream_uuid, dream_quality, dream_snippets, dream_standards)
- **dream_quality**: Minimum >= 1.0.0 (forced by: dream_standards)
- **gleam_regexp**: Minimum >= 1.0.0 (forced by: dream_test)
- **simplifile**: Minimum >= 2.7.0 (forced by: dream_quality)

## Full Compatibility Table

| Package           | Current Constraint   | Lowest | Highest | Available | Tested | Status |
|-------------------|----------------------|--------|---------|-----------|--------|--------|
| dream_errors      | >= 2.0.0 and < 3.0.0 | 2.0.0  | 2.0.0   | 2         | 2      | ✅      |
| dream_uuid        | >= 1.0.0 and < 2.0.0 | 1.0.0  | 1.0.0   | 1         | 1      | ✅      |
| gleam_erlang      | >= 1.0.0 and < 2.0.0 | 1.1.0  | 1.2.0   | 46        | 46     | ✅      |
| gleam_json        | >= 3.0.0 and < 4.0.0 | 3.0.2  | 3.1.0   | 18        | 18     | ✅      |
| gleam_otp         | >= 1.0.0 and < 2.0.0 | 1.1.0  | 1.3.0   | 39        | 39     | ✅      |
| gleam_stdlib      | >= 1.0.0 and < 2.0.0 | 1.0.0  | 1.3.2   | 106       | 106    | ✅      |
| gleam_time        | >= 1.0.0 and < 2.0.0 | 1.6.0  | 1.12.0  | 15        | 15     | ✅      |
| opentelemetry_api | >= 1.5.0 and < 2.0.0 | 1.5.0  | 1.5.1   | 24        | 24     | ✅      |
| dream_quality     | 1.0.0                | 1.0.0  | 1.0.0   | 1         | 1      | ✅      |
| dream_snippets    | >= 1.0.0 and < 2.0.0 | 1.0.0  | 1.0.0   | 1         | 1      | ✅      |
| dream_standards   | 1.0.0                | 1.0.0  | 1.0.0   | 1         | 1      | ✅      |
| dream_test        | >= 3.0.0 and < 4.0.0 | 3.0.0  | 3.1.0   | 12        | 12     | ✅      |
| gleam_regexp      | >= 1.0.0 and < 2.0.0 | 1.0.0  | 1.1.1   | 3         | 3      | ✅      |
| simplifile        | >= 2.3.0 and < 3.0.0 | 2.7.0  | 2.7.0   | 45        | 45     | ✅      |

## Resolved Dependencies at Boundaries



What other dependencies resolved to when each package was pinned at its boundaries:



### dream_errors

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

### dream_uuid

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

### gleam_erlang

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.1.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.2.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

### gleam_json

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.0.2
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

### gleam_otp

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.1.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

### gleam_stdlib

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.0.0
  - gleam_time: 1.11.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

### gleam_time

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.6.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

### opentelemetry_api

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.0
  - simplifile: 2.7.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

### dream_quality

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

### dream_snippets

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

### dream_standards

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

### dream_test

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.0.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

### gleam_regexp

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.0.0
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

### simplifile

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - dream_uuid: 1.0.0
  - gleam_erlang: 1.3.0
  - gleam_json: 3.1.0
  - gleam_otp: 1.3.0
  - gleam_regexp: 1.1.1
  - gleam_stdlib: 1.3.2
  - gleam_time: 1.12.0
  - opentelemetry_api: 1.5.1
  - simplifile: 2.7.0



## Methodology

1. Parse `gleam.toml` to extract dependencies
2. Fetch available versions for each package from Hex.pm
3. Build constraint matrix to identify theoretical minimum versions
4. For each package, use binary search to find:
   - **Lowest compatible**: Start from theoretical minimum, search upward
   - **Highest compatible**: Start from newest version, search downward
5. For each version tested:
   - Pin the package to that exact version (`== X.Y.Z`)
   - Open all other packages to `>= 0.0.0`
   - Run `gleam deps download` to verify resolution
   - Run configured test commands
6. Test all discovered minimums together (combination test)
7. Generate reports