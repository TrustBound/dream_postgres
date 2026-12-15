#!/bin/sh
# Checks that no page of the built docs shows `@internal`. The docs print a
# type of an internal module as `@internal Name`: a name that users cannot
# import or read about. A public type alias of a hidden type prints that
# way, so each public type is declared in its public module instead (rule 6
# of Dream's public API rules).
#
# Run it from the repository root, after the docs build:
#
#   gleam docs build
#   sh .github/scripts/check-docs-internal.sh
set -eu

package=$(sed -n 's/^name = "\(.*\)"$/\1/p' gleam.toml)
docs="build/dev/docs/$package"

if [ ! -d "$docs" ]; then
  echo "Error: $docs does not exist."
  echo "Fix: run gleam docs build first."
  exit 1
fi

# The text of each page, without its HTML tags, so a name split by a link
# still reads as `@internal Name`.
found=$(
  find "$docs" -name '*.html' | sort | while read -r page; do
    sed 's/<[^>]*>//g' "$page" |
      grep -n '@internal' |
      sed "s#^#${page#"$docs"/}:#" || true
  done
)

if [ -n "$found" ]; then
  echo "These docs pages show @internal, a type that users cannot import:"
  echo "$found"
  echo "Fix: declare each public type in its public module, not as an alias of a hidden type."
  exit 1
fi

echo "No docs page shows @internal."
