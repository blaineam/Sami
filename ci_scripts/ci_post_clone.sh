#!/bin/bash
# Xcode Cloud post-clone for Sami.
#
# This repo commits its .xcodeproj, so nothing has to be generated here. The only
# job of this script is to stop runs that a docs-only push should never have
# started in the first place.
set -euo pipefail

# Stop at once when this version is already on sale (shared guard, pinned). Goes on if it can't be fetched.
if guard=$(curl -fsSL --max-time 20 https://raw.githubusercontent.com/blaineam/ark/269cfb610acf7041a0ebe5f9124fed78f88bf99e/ci/xcc-version-guard.sh); then
  bash -c "$guard" xcc-version-guard "${CI_PRIMARY_REPOSITORY_PATH:-.}" || exit 1
fi

# ---- docs-only guard ------------------------------------------------------
# Mirrors the workflow's Files-and-Folders start condition in App Store Connect
# (that filter is the real gate; this is belt-and-braces for what it misses).
# If EVERY file changed in this commit is docs / screenshots / store metadata,
# there is nothing to build.
#
# NOTE: exiting non-zero is the ONLY way to stop an Xcode Cloud run early. A run
# that ends with the banner below is a DELIBERATE SKIP, not a broken build.
__REPO="${CI_PRIMARY_REPOSITORY_PATH:-$(pwd)}"
if ( cd "$__REPO" && git rev-parse HEAD~1 >/dev/null 2>&1 ); then
    __CHANGED="$(cd "$__REPO" && git diff --name-only HEAD~1 HEAD || true)"
    __RELEVANT="$(printf '%s\n' "$__CHANGED" | grep -vE '(^|/)(docs|screenshots|appstore|AppStore|Documentation|\.claude)/|\.(md|monkr)$|(^|/)(\.local-ci\.conf|\.local-screenshots\.conf|knox\.config\.mjs|soren\.config\.mjs|changelog\.txt|build\.log)$' || true)"
    if [ -n "$__CHANGED" ] && [ -z "$__RELEVANT" ]; then
        echo "=============================================================="
        echo "  BUILD SKIPPED — this is NOT a failure."
        echo "  Every file in this commit is docs/screenshots/metadata:"
        printf '%s\n' "$__CHANGED" | sed 's/^/    /'
        echo "  Nothing here affects the app binary, so the run stops now"
        echo "  instead of burning compute minutes and uploading a build."
        echo "=============================================================="
        exit 1
    fi
fi
# ---- end docs-only guard --------------------------------------------------

# ---- Miller Suite registry -------------------------------------------------
# Sami/Suite/MillerSuiteRegistry.json is git-ignored (private), but the project
# copies it into the app, so the archive fails without the file. Xcode Cloud
# takes it from the secret environment variable MILLER_SUITE_REGISTRY_B64
# (base64 of the file). Without the secret an empty registry is written: the
# build then succeeds, but the Suite covers nothing in it (the app's own
# purchases still work), so such a build must not be submitted to the store.
SUITE_REGISTRY="$__REPO/Sami/Suite/MillerSuiteRegistry.json"
if [ -n "${MILLER_SUITE_REGISTRY_B64:-}" ]; then
    printf '%s' "$MILLER_SUITE_REGISTRY_B64" | base64 -D > "$SUITE_REGISTRY"
    plutil -convert json -o /dev/null "$SUITE_REGISTRY" \
        || { echo "❌ MILLER_SUITE_REGISTRY_B64 does not decode to JSON"; exit 1; }
    echo "==> Miller Suite registry provided from the environment"
elif [ ! -f "$SUITE_REGISTRY" ]; then
    echo '{}' > "$SUITE_REGISTRY"
    echo "⚠️  MILLER_SUITE_REGISTRY_B64 is not set: EMPTY Miller Suite registry. Do NOT submit this build."
fi
# ---- end Miller Suite registry ---------------------------------------------
echo "=== Sami: post-clone complete (build-relevant changes present) ==="
