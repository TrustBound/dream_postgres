#!/bin/sh
# Checks that no public function, constant or constructor names a type from
# a module that gleam.toml lists in `internal_modules`. A user cannot name
# such a type, so a public signature that shows it is a fault. A hidden type
# is allowed when a public type alias names it. An `@internal` function is
# not in the package interface, so it is never checked.
#
# Run it from the repository root, after the build:
#
#   gleam export package-interface --out build/interface.json
#   sh .github/scripts/check-hidden-types.sh build/interface.json
set -eu

interface=${1:-build/interface.json}

if [ ! -f "$interface" ]; then
  echo "Error: $interface does not exist."
  echo "Fix: run gleam export package-interface --out $interface first."
  exit 1
fi

# The entries of internal_modules, as a JSON list of strings.
hidden_patterns=$(
  sed -n '/^internal_modules = \[/,/^\]/p' gleam.toml |
    grep -o '"[^"]*"' |
    jq -s -c '.'
)

leaks=$(jq -r --argjson patterns "$hidden_patterns" '
  def hidden($name):
    any($patterns[]; . as $pattern
      | if $pattern | endswith("/*") then $name | startswith($pattern[:-1])
      else $name == $pattern end);
  def named_types: [.. | objects | select(.kind? == "named")];
  def hidden_names:
    named_types[] | select(hidden(.module)) | "\(.module).\(.name)";
  ([.modules[]."type-aliases"[].alias | hidden_names] | unique) as $aliased
  | [ .modules | to_entries[] | .key as $module | .value
      | ( (.functions | to_entries[] | {item: .key, value: .value})
        , (.constants | to_entries[] | {item: .key, value: .value.type})
        , (.types[].constructors[] | {item: .name, value: .parameters}) )
      | "\($module).\(.item)" as $item
      | .value | hidden_names
      | select(IN($aliased[]) | not)
      | "\($item) names \(.)" ]
  | unique[]
' "$interface")

if [ -n "$leaks" ]; then
  echo "Public items name hidden types:"
  echo "$leaks" | sed 's/^/  /'
  echo "Make the type public, give it a public alias, or mark the function @internal."
  exit 1
fi

echo "No public item names a hidden type."
