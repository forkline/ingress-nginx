# Release Process

This document describes the release process for ingress-nginx.

## Overview

The release process is fully automated using git-cliff for changelog generation and GitHub Actions for artifact building and publishing.

## Date-based Versioning

This project uses **date-based versioning** (format: `vYYYY.M.D` or `vYYYY.M.D-N` for multiple releases per day, using semver pre-release notation for Helm compatibility).

Examples:
- `v2026.4.3` - First release on April 3, 2026
- `v2026.4.3-1` - Second release on April 3, 2026 (semver pre-release)

### Why Date-based Versioning?

Since this is a **maintenance-only project** that:
- Does NOT add new features
- Does NOT make breaking changes
- Only updates dependencies and fixes bugs

Semantic versioning is meaningless here. Date versions clearly answer: **"When was this last maintained for security?"**

## Creating a Release

### Prerequisites

- You must be on the `main` branch with no uncommitted changes
- All changes should be merged to `main` first
- Ensure you have `git-cliff` installed

### Automated Release Script

Run the release script:

```bash
.ci/release.sh
```

This script will:
1. Verify you're on `main` branch with no unmerged commits
2. Prompt for the new version (date-based format)
3. Update the TAG file
4. Update Chart.yaml (appVersion and version)
5. Generate CHANGELOG with git-cliff
6. Regenerate the `artifacthub.io/changes` annotation in Chart.yaml from the new CHANGELOG section
7. Create a release commit

### Manual Release Process

If you need more control:

```bash
# 1. Update version in TAG file
echo "v2026.4.4" > TAG

# 2. Update version in all files
make update-version

# 3. Update CHANGELOG
make update-changelog

# 4. Commit the changes
git add .
git commit -m "release: prepare v2026.4.4"
```

### What Happens Next

After pushing to `main`:

1. **Auto-tag workflow** automatically creates a GPG-signed tag
2. **Release workflow** builds and publishes:
   - Docker images (controller, nginx, kube-webhook-certgen)
   - Helm chart (OCI to ghcr.io), after the image publication job succeeds
   - kubectl plugin binaries
   - GitHub release with changelog

### Image digest pinning

The Helm publication job runs only after the release images have been pushed.
It resolves and validates registry digests (multi-platform indexes for
the Forkline images) and inserts them into the packaged chart. The optional
default backend uses the upstream amd64 image and is pinned as well.
Source values stay empty so a version bump cannot retain a previous release's
digests. Published image tags are reused on retries; registry errors other than
a missing image fail the job rather than triggering an overwrite.

## Version Updates

The `update-version` Makefile target updates:
- `TAG` - Main version file
- `charts/ingress-nginx/Chart.yaml` - Helm chart version and appVersion

## Changelog Generation

Changelogs are generated using [git-cliff](https://github.com/orhun/git-cliff) with conventional commits:

- `cliff.toml` - Main CHANGELOG generation
- `.ci/generate-chart-annotations.py` - Helm chart Artifact Hub annotations

### Chart Annotations

The `artifacthub.io/changes` annotation in `charts/ingress-nginx/Chart.yaml` is
regenerated automatically by `.ci/release.sh` after the CHANGELOG is generated.
`.ci/generate-chart-annotations.py` reads the newest release section of
`CHANGELOG.md`, rewrites key dependency updates (NGINX, Kubernetes client,
Alpine base image, Helm) into user-facing entries and drops Go module internal
noise (module bumps and digests), then replaces the annotation block.

It can also be run manually:

```bash
python3 .ci/generate-chart-annotations.py CHANGELOG.md charts/ingress-nginx/Chart.yaml
```

## Release Checklist

Before creating a release:

- [ ] All dependency updates merged
- [ ] Tests passing (`make test`)
- [ ] E2E tests passing (if applicable)
- [ ] CHANGELOG reviewed
- [ ] Version follows date-based format
- [ ] No uncommitted changes

## Troubleshooting

### Tag Already Exists

If you see "Tag already exists":
- The version in CHANGELOG.md already has a tag
- Update CHANGELOG.md with a new version

### Wrong Version Format

Version must match: `vYYYY.M.D` or `vYYYY.M.D-N`

Valid examples:
- `v2026.4.3`
- `v2026.12.31`
- `v2026.4.3-1`

Invalid examples:
- `v1.15.8` (semantic versioning)
- `2026.4.3` (missing 'v' prefix)
- `v2026.04.03` (must NOT use zero-padding for semver compatibility)
