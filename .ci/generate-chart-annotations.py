#!/usr/bin/env python3
import re
import sys


FRIENDLY_NAMES = {
    'nginx/nginx': ('NGINX', 0),
    'kubernetes/kubernetes': ('Kubernetes client', 1),
    'alpine': ('Alpine base image', 2),
    'helm': ('Helm', 3),
}

DEPENDENCY_PATTERN = re.compile(
    r'- Update (?:dependency|module) (\S+) to (v?[\d.]+)'
)
DOCKER_TAG_PATTERN = re.compile(
    r'- Update (\S+) Docker tag to (v?[\d.]+)'
)
COMMIT_LINK_PATTERN = re.compile(
    r'\s*\(\[[0-9a-f]{7,40}\]\([^)]*\)\)'
)
SCOPE_TAG_PATTERN = re.compile(
    r'\s*\((?:deps|security|chore|ci|build|release|nginx|template|lua|'
    r'admission|api|controller|helm|e2e|webhook|image|config)\)'
)
GO_MODULES_PATTERN = re.compile(
    r'- Update go modules\b'
)
MODULE_PATTERN = re.compile(
    r'- Update module (\S+) to '
)
DIGEST_PATTERN = re.compile(
    r'- Update (\S+) digest(?:s)?\b'
)
PRECOMMIT_PATTERN = re.compile(
    r'- Update pre-commit hook'
)

RANK_OTHER = 6


def is_go_package_path(name):
    first = name.split('/', 1)[0]
    return '.' in first


def clean_line(line):
    cleaned = COMMIT_LINK_PATTERN.sub('', line)
    cleaned = SCOPE_TAG_PATTERN.sub('', cleaned)
    return cleaned.strip()


def extract_latest_release_entries(changelog_path):
    with open(changelog_path, 'r') as f:
        content = f.read()

    lines = content.split('\n')
    entries = []
    found_first_release = False

    for line in lines:
        if re.match(r'^## \[', line):
            if found_first_release:
                break
            found_first_release = True
            continue
        if not found_first_release:
            continue
        if line.startswith('- '):
            cleaned = clean_line(line)
            if cleaned:
                entries.append(cleaned)

    return entries


def friendly_for(dep_name, version):
    for key, (name, rank) in FRIENDLY_NAMES.items():
        if dep_name == key or dep_name.endswith('/' + key):
            return f'Update {name} to {version}', rank
    return None, None


def generate_annotations(entries):
    annotations = []
    seen_go_modules = False
    seen_precommit = False

    for entry in entries:
        dep_match = DEPENDENCY_PATTERN.match(entry)
        if dep_match:
            dep_name = dep_match.group(1)
            dep_ver = dep_match.group(2)
            friendly, rank = friendly_for(dep_name, dep_ver)
            if friendly is not None:
                annotations.append((rank, friendly))
            elif MODULE_PATTERN.match(entry):
                pass
            elif is_go_package_path(dep_name):
                pass
            else:
                annotations.append(
                    (5, f'Update {dep_name} to {dep_ver}')
                )
            continue

        docker_match = DOCKER_TAG_PATTERN.match(entry)
        if docker_match:
            tag_name = docker_match.group(1)
            tag_ver = docker_match.group(2)
            key = tag_name.lower()
            if 'alpine' in key:
                name, rank = FRIENDLY_NAMES['alpine']
                annotations.append((rank, f'Update {name} to {tag_ver}'))
            elif not is_go_package_path(tag_name):
                annotations.append(
                    (5, f'Update {tag_name} Docker tag to {tag_ver}')
                )
            continue

        if GO_MODULES_PATTERN.match(entry):
            if not seen_go_modules:
                annotations.append((4, entry[2:].strip()))
                seen_go_modules = True
            continue

        if MODULE_PATTERN.match(entry):
            continue

        digest_match = DIGEST_PATTERN.match(entry)
        if digest_match:
            if is_go_package_path(digest_match.group(1)):
                continue
            annotations.append((4, entry[2:].strip()))
            continue

        if PRECOMMIT_PATTERN.match(entry):
            if not seen_precommit:
                annotations.append((5, 'Update pre-commit hooks'))
                seen_precommit = True
            continue

        text = entry[2:].strip()
        if text:
            annotations.append((RANK_OTHER, text))

    annotations.sort(key=lambda item: item[0])
    return [text for _, text in annotations]


def update_chart_yaml(chart_path, annotations):
    yaml_lines = [f'    - "{ann}"' for ann in annotations]
    annotation_value = '\n'.join(yaml_lines) + '\n'

    with open(chart_path, 'r') as f:
        content = f.read()

    pattern = re.compile(
        r'(  artifacthub\.io/changes: \|)\n((?:    - .*\n)*)',
        re.MULTILINE
    )

    if not pattern.search(content):
        sys.exit(f'Error: could not find artifacthub.io/changes in {chart_path}')

    new_content = pattern.sub(r'\1\n' + annotation_value, content, count=1)

    with open(chart_path, 'w') as f:
        f.write(new_content)


def main():
    changelog_path = sys.argv[1] if len(sys.argv) > 1 else 'CHANGELOG.md'
    chart_path = sys.argv[2] if len(sys.argv) > 2 else 'charts/ingress-nginx/Chart.yaml'

    entries = extract_latest_release_entries(changelog_path)
    if not entries:
        print(
            f'Warning: no changelog entries found for the latest release in {changelog_path}',
            file=sys.stderr,
        )
        sys.exit(1)

    annotations = generate_annotations(entries)
    if not annotations:
        print('Warning: no annotations generated', file=sys.stderr)
        sys.exit(1)

    update_chart_yaml(chart_path, annotations)
    print(
        f'Updated artifacthub.io/changes in {chart_path} '
        f'with {len(annotations)} entries'
    )


if __name__ == '__main__':
    main()
