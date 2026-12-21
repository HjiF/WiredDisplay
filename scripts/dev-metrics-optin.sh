#!/bin/bash
# Sourced by build-host-app.sh and install-ipad-app.sh (P1-335, P-065).
# Dev metrics stay on for every build installed on a machine that opts in:
#   WD_DEV_METRICS=1 (or 0 to skip), or the local, never-published file
#   docs/evidence/dev-metrics.on in the main checkout.
# Opting in only drops a marker next to the metrics file on this Mac or the
# cabled iPad; the build itself is unchanged, so release builds stay clean.
wd_dev_metrics_wanted() {
  case "${WD_DEV_METRICS:-}" in
    1|yes|YES|on) return 0 ;;
    0|no|NO|off) return 1 ;;
  esac
  local root common
  root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
  [ -f "$root/docs/evidence/dev-metrics.on" ] && return 0
  common="$(git rev-parse --git-common-dir 2>/dev/null || true)"
  [ -n "$common" ] && [ -f "$common/../docs/evidence/dev-metrics.on" ] && return 0
  return 1
}
