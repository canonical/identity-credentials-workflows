working-directory := "."
set working-directory := working-directory

j := "just working-directory=" + quote(working-directory)
export PATH := env("PATH") + ":" + env("HOME") + "/go/bin" + ":" + env("HOME") + "/.bun/bin"

set allow-duplicate-recipes
set allow-duplicate-variables
set positional-arguments

# print list of available commands
[default]
help:
    just --list --unsorted

# =============================================================================
# Install Dependencies
# =============================================================================

# install and bootstrap dependencies via a generated concierge configuration
setup:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "installing requested toolchains: ${TOOLCHAINS:-none}"

    sudo snap install yq

    config="concierge.yaml"
    touch "$config"

    toolchains=(${TOOLCHAINS:-})
    for toolchain in "${toolchains[@]}"; do
        echo "installing toolchain: $toolchain"
        case "$toolchain" in
            go)
                go_version="${GO_VERSION:-}"
                if [ -z "$go_version" ] && [ -f "go.mod" ]; then
                    go_version=$(grep -m1 '^go[[:space:]]' go.mod | awk '{print $2}' | cut -d. -f1,2)
                    echo "Detected Go version from go.mod: $go_version"
                fi
                yq -i ".host.snaps.go.channel = \"${go_version:-latest}/stable\"" "$config"
                ;;
            python)
                yq -i '.host.snaps.astral-uv.channel = "latest/stable"' "$config"
                ;;
            typescript)
                sudo apt-get update
                sudo apt-get install -y unzip
                curl -fsSL https://bun.com/install | bash
                bun --version
                ;;
            charmcraft)
                yq -i '.providers.lxd.enable = true' "$config"
                [ -n "${LXD_CHANNEL:-}" ] && yq -i ".providers.lxd.channel = \"${LXD_CHANNEL}\"" "$config"
                yq -i ".host.snaps.charmcraft.channel = \"${CHARMCRAFT_CHANNEL:-latest/stable}\"" "$config"
                ;;
            snapcraft)
                yq -i '.providers.lxd.enable = true' "$config"
                [ -n "${LXD_CHANNEL:-}" ] && yq -i ".providers.lxd.channel = \"${LXD_CHANNEL}\"" "$config"
                yq -i ".host.snaps.snapcraft.channel = \"${SNAPCRAFT_CHANNEL:-latest/stable}\"" "$config"
                ;;
            rockcraft)
                yq -i '.providers.lxd.enable = true' "$config"
                [ -n "${LXD_CHANNEL:-}" ] && yq -i ".providers.lxd.channel = \"${LXD_CHANNEL}\"" "$config"
                yq -i ".host.snaps.rockcraft.channel = \"${ROCKCRAFT_CHANNEL:-latest/stable}\"" "$config"
                ;;
            juju-k8s)
                yq -i '.providers.k8s.enable = true | .providers.k8s.bootstrap = true' "$config"
                yq -i '.providers.lxd.enable = true' "$config"
                [ -n "${K8S_CHANNEL:-}" ] && yq -i ".providers.k8s.channel = \"${K8S_CHANNEL}\"" "$config"
                # concierge's k8s preset settings: a load balancer (replaces metallb), local storage and networking
                yq -i '.providers.k8s.bootstrap-constraints.root-disk = "2G"' "$config"
                yq -i '.providers.k8s.features.load-balancer.l2-mode = "true"' "$config"
                yq -i '.providers.k8s.features.load-balancer.cidrs = "10.43.45.0/28"' "$config"
                yq -i '.providers.k8s.features.local-storage = {} | .providers.k8s.features.network = {}' "$config"
                {{ j }} configure-juju "$config"
                ;;
            juju-machine)
                yq -i '.providers.lxd.enable = true | .providers.lxd.bootstrap = true' "$config"
                [ -n "${LXD_CHANNEL:-}" ] && yq -i ".providers.lxd.channel = \"${LXD_CHANNEL}\"" "$config"
                {{ j }} configure-juju "$config"
                ;;
            *) echo "unknown toolchain: $toolchain" >&2; exit 1;;
        esac
    done

    extra_snaps=(${EXTRA_SNAPS:-})
    for snap in "${extra_snaps[@]}"; do
        sudo snap install "$snap" || true
    done

    if [ -n "${EXTRA_DEBS:-}" ]; then
        sudo apt-get update
        sudo apt-get install -y $EXTRA_DEBS
    fi

    if [ -s "$config" ]; then
        cat "$config"
        sudo snap install concierge --classic --channel=latest/stable
        sudo concierge prepare -c "$config"
    fi

# add the juju settings shared by every juju toolchain to a concierge configuration
[private]
configure-juju config:
    #!/usr/bin/env bash
    set -euo pipefail
    config="$1"

    [ -n "${JUJU_CHANNEL:-}" ] && yq -i ".juju.channel = \"${JUJU_CHANNEL}\"" "$config"
    # the default 20-minute bootstrap timeout is too short on busy CI runners
    yq -i '.juju.extra-bootstrap-args = "--config bootstrap-timeout=1800"' "$config"
    yq -i '.juju.model-defaults.test-mode = "true"' "$config"

[private]
install-bun:
    #!/usr/bin/env bash
    set -euo pipefail
    bun install

[private]
install-python:
    #!/usr/bin/env bash
    set -euo pipefail
    uv sync

# =============================================================================
# Code Health
# =============================================================================

# run linters, formatters, and other code health tools
code-health:
    #!/usr/bin/env bash
    set -euo pipefail

    if [ "${GO_ENABLED:-false}" = "true" ]; then
        {{ j }} code-health-go
    fi
    if [ "${PYTHON_ENABLED:-false}" = "true" ]; then
        {{ j }} code-health-python
    fi
    if [ "${TYPESCRIPT_ENABLED:-false}" = "true" ]; then
        {{ j }} code-health-typescript
    fi
    if [ "${CHARMCRAFT_ENABLED:-false}" = "true" ]; then
        {{ j }} lint-charmcraft
    fi
    if [ "${SNAPCRAFT_ENABLED:-false}" = "true" ]; then
        {{ j }} lint-snapcraft
    fi
    if [ "${ROCKCRAFT_ENABLED:-false}" = "true" ]; then
        {{ j }} lint-rockcraft
    fi
    if [ "${GRAFANA_ENABLED:-false}" = "true" ]; then
        {{ j }} lint-grafana
    fi

[private]
code-health-go:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "linting Golang code..."

    sudo snap install golangci-lint --classic --channel=latest/stable
    go vet ./...
    golangci-lint run ./...

[private]
code-health-typescript: install-bun
    #!/usr/bin/env bash
    set -euo pipefail
    echo "linting TypeScript code..."

    bun run code-health

[private]
code-health-python: install-python
    #!/usr/bin/env bash
    set -euo pipefail
    echo "linting Python code..."

    uv tool install tox --with tox-uv 2>/dev/null || true
    tox -e lint
    tox -e static
    tox -e format -- --check

[private]
lint-grafana:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "linting Grafana dashboards..."

    go install github.com/grafana/dashboard-linter@v0.1.1
    dashboard-linter lint "$GRAFANA_DASHBOARD_FILE_PATH" --strict -c grafana.lint

[private]
lint-charmcraft:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "linting charm..."

    charmcraft expand-extensions

[private]
lint-snapcraft:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "linting snap..."

    snapcraft lint

[private]
lint-rockcraft:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "linting rock..."

    rockcraft expand-extensions

# =============================================================================
# Unit Testing
# =============================================================================

# run unit tests
test-unit:
    #!/usr/bin/env bash
    set -euo pipefail

    if [ "${GO_ENABLED:-false}" = "true" ]; then
        {{ j }} test-unit-go
    fi
    if [ "${PYTHON_ENABLED:-false}" = "true" ]; then
        {{ j }} test-unit-python
    fi
    if [ "${TYPESCRIPT_ENABLED:-false}" = "true" ]; then
        {{ j }} test-unit-typescript
    fi

[private]
test-unit-go:
    #!/usr/bin/env bash
    set -euo pipefail

    go test -v -cover ./...

[private]
test-unit-typescript: install-bun
    #!/usr/bin/env bash
    set -euo pipefail

    bun run test

[private]
test-unit-python: install-python
    #!/usr/bin/env bash
    set -euo pipefail

    uv tool install tox --with tox-uv
    tox -e unit

# =============================================================================
# Security Scanning
# =============================================================================

# run security scanning tools and generate reports
security-scan:
    #!/usr/bin/env bash
    set -euo pipefail

    if [ "${GO_SCAN_ENABLED:-false}" = "true" ]; then
        {{ j }} secscan-go
    fi
    if [ "${KEV_SCAN_ENABLED:-false}" = "true" ]; then
        {{ j }} secscan-identify-kevs
    fi

[private]
secscan-identify-kevs:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "identifying known exploited vulnerabilities (KEVs)"

    {{ justfile_directory() }}/scripts/identify-kevs.sh "$GITHUB_REPOSITORY" > cves.txt
    {{ justfile_directory() }}/scripts/create-sarif.sh < cves.txt > cves.sarif
    {{ justfile_directory() }}/scripts/upload-sarif.sh cves.sarif "$GITHUB_REPOSITORY"

[private]
secscan-go:
    #!/usr/bin/env bash
    set -euo pipefail

    # Gosec Scan
    go install github.com/securego/gosec/v2/cmd/gosec@v2.27.1
    gosec ./...

    gosec -fmt sarif -out results.sarif ./...

    # Trivy Scan
    go install github.com/aquasecurity/trivy/cmd/trivy@v0.45.1
    trivy fs --scanners vuln,secret,misconfig .

# TODO: this should be outside,
# since it doesn't operate on the code or its artifacts
[private]
secscan-canonical:
    #!/usr/bin/env bash
    set -euo pipefail

    sudo snap install canonical-secscan-client
    sudo snap connect canonical-secscan-client:home system:home

    sudo snap install juju --channel=4.0/stable
    juju download <charm-name> --arch=<architecture> --channel=<channel> --filepath=charm-under-test.charm

    set +e
    secscan-client --batch submit --scanner trivy --type package --format charm charm-under-test.charm --wait-and-print | tee charm-secscan.txt
    echo "secscan-return-code=$?"
    set -e

# =============================================================================
# Build
# =============================================================================

# build artifacts
build:
    #!/usr/bin/env bash
    set -euo pipefail

    if [ "${GO_ENABLED:-false}" = "true" ]; then
        {{ j }} build-go
    fi
    if [ "${PYTHON_ENABLED:-false}" = "true" ]; then
        {{ j }} build-python
    fi
    if [ "${TYPESCRIPT_ENABLED:-false}" = "true" ]; then
        {{ j }} build-typescript
    fi
    if [ "${CHARMCRAFT_ENABLED:-false}" = "true" ]; then
        {{ j }} build-charm
    fi
    if [ "${SNAPCRAFT_ENABLED:-false}" = "true" ]; then
        {{ j }} build-snap
    fi
    if [ "${ROCKCRAFT_ENABLED:-false}" = "true" ]; then
        {{ j }} build-rock
    fi

[private]
build-python: install-python
    #!/usr/bin/env bash
    set -euo pipefail

    uv build

[private]
build-typescript: install-bun
    #!/usr/bin/env bash
    set -euo pipefail

    bun run build

[private]
build-go:
    #!/usr/bin/env bash
    set -euo pipefail

    go build ./...

[private]
build-charm:
    #!/usr/bin/env bash
    set -euo pipefail

    charmcraft fetch-libs
    charmcraft pack --verbose

[private]
build-snap:
    #!/usr/bin/env bash
    set -euo pipefail

    snapcraft pack --verbose
    mv "$(ls *.snap 2>/dev/null | head -n 1)" "$(ls *.snap 2>/dev/null | head -n 1 | sed -E 's/^([^_]+)_[^_]+_([^_]+)\.snap$/\1-\2.snap/')"
    ls

[private]
build-rock:
    #!/usr/bin/env bash
    set -euo pipefail

    rockcraft pack --verbose
    mv "$(ls *.rock 2>/dev/null | head -n 1)" "$(ls *.rock 2>/dev/null | head -n 1 | sed -E 's/^([^_]+)_[^_]+_([^_]+)\.rock$/\1-\2.rock/')"
    ls

# =============================================================================
# Integration Testing
# =============================================================================

# test built artifacts in a production-like environment
test-integration:
    #!/usr/bin/env bash
    set -euo pipefail

    if [ "${CHARM_ENABLED:-false}" = "true" ]; then
        {{ j }} test-integration-charm
    fi
    if [ "${SNAP_ENABLED:-false}" = "true" ]; then
        {{ j }} test-integration-snap
    fi
    if [ "${ROCK_ENABLED:-false}" = "true" ]; then
        {{ j }} test-integration-rock
    fi

[private]
test-integration-charm: install-python
    #!/usr/bin/env bash
    set -euo pipefail
    echo "running integration test for $CHARM_FILE_NAME"

    uv tool install tox --with tox-uv
    args=(--charm_path "$CHARM_FILE_NAME")

    # TEST_MODULE (e.g. test_core) runs only that module, by ignoring every other one,
    # since tox passes the whole test directory to pytest
    if [ -n "${TEST_MODULE:-}" ]; then
        for f in tests/integration/test_*.py; do
            [ "$(basename "$f" .py)" = "$TEST_MODULE" ] || args+=(--ignore="$f")
        done
    fi

    # EXTRA_ARGS is split with shell quoting rules and expands environment variables
    # (e.g. "--base=ubuntu@$CHARM_BASE"), but never runs commands
    if [ -n "${EXTRA_ARGS:-}" ]; then
        parsed="$(mktemp)"
        python3 -c 'import os, shlex, sys; sys.stdout.write("\0".join(shlex.split(os.path.expandvars(os.environ["EXTRA_ARGS"]))))' > "$parsed"
        mapfile -d '' -t extra_args < "$parsed"
        rm -f "$parsed"
        args+=("${extra_args[@]}")
    fi

    tox -e integration -- "${args[@]}"

# print the path of the built charm in built/ for CHARM_BASE and CHARM_ARCH
find-charm:
    #!/usr/bin/env bash
    set -euo pipefail
    shopt -s nullglob

    name="$(yq -r '.name' charmcraft.yaml)"
    arch="${CHARM_ARCH:-amd64}"

    if [ -n "${CHARM_BASE:-}" ]; then
        charms=(built/"${name}"_*ubuntu@"${CHARM_BASE}"-"${arch}".charm)
    else
        charms=(built/"${name}"_*"${arch}"*.charm)
    fi
    if [ "${#charms[@]}" -ne 1 ]; then
        echo "expected exactly one $name charm for base '${CHARM_BASE:-any}' and arch '$arch' in built/, found ${#charms[@]}:" >&2
        ls -1 built >&2 || true
        exit 1
    fi
    echo "${charms[0]}"

# hook run before the charm integration tests; override it to prepare suite-specific dependencies
pre-integration-test:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "no pre-integration-test steps defined"

# collect juju status, debug logs, crashdumps and charmcraft logs into INTEGRATION_LOGS_DIR
collect-integration-logs:
    #!/usr/bin/env bash
    set -uo pipefail
    out="${INTEGRATION_LOGS_DIR:-integration-logs}"
    mkdir -p "$out"

    cp ~/.local/state/charmcraft/log/*.log "$out"/ 2>/dev/null
    cp juju-crashdump-*.tar.xz juju-debug.log juju-units.yaml "$out"/ 2>/dev/null

    if ! command -v juju >/dev/null; then
        exit 0
    fi
    juju controllers > "$out/juju-controllers.txt" 2>&1
    models=$(juju models --format json 2>/dev/null | jq -r '.models[]?."short-name"' 2>/dev/null | grep -v '^controller$')
    crashdump=false
    if sudo snap install juju-crashdump --classic >/dev/null 2>&1; then
        crashdump=true
    fi
    for model in $models; do
        echo "collecting logs for model $model"
        juju status -m "$model" --relations --storage > "$out/juju-status-$model.txt" 2>&1
        juju debug-log -m "$model" --replay --no-tail > "$out/juju-debug-log-$model.txt" 2>&1
        if [ "$crashdump" = true ]; then
            (cd "$out" && timeout 600 juju-crashdump -m "$model" -a debug-layer -a config) \
                || echo "juju-crashdump failed for model $model"
        fi
    done
    exit 0

[private]
test-integration-snap:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "running integration test for $SNAP_FILE_NAME"

    sudo snap install --dangerous $SNAP_FILE_NAME
    if [ -n "${SNAP_SERVICE_NAME:-}" ]; then
        sudo snap start "$SNAP_SERVICE_NAME"
        sleep 10
        if [ -n "${SNAP_SERVICE_PORT:-}" ] && [ "$SNAP_SERVICE_PORT" != "0" ]; then
            if ss -tuln | grep ":${SNAP_SERVICE_PORT}"; then
                echo "service is listening on port ${SNAP_SERVICE_PORT}"
            else
                echo "service is NOT listening on port ${SNAP_SERVICE_PORT}"
                sudo snap remove --purge "$SNAP_FILE_NAME"
                exit 1
            fi
        fi
    fi

    command -v "$SNAP_EXECUTABLE_NAME" >/dev/null
    "$SNAP_EXECUTABLE_NAME" --help

[private]
test-integration-rock:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "running integration test for $ROCK_FILE_NAME"

    sudo rockcraft.skopeo --insecure-policy copy \
        oci-archive:"$ROCK_FILE_NAME" \
        docker-daemon:"$ROCK_FILE_NAME:latest"
    docker run --rm -d --name rock-integration-test "$ROCK_FILE_NAME:latest"
    sleep 5

    if docker ps | grep rock-integration-test; then
        echo "rock container is running successfully"
    else
        echo "rock container failed to start"
        docker logs rock-integration-test
        exit 1
    fi

# =============================================================================
# Publishing
# =============================================================================

# publish built artifacts to their respective stores/registries
publish:
    #!/usr/bin/env bash
    set -euo pipefail

    if [ "${PUBLISH_CHARM:-false}" = "true" ]; then
        {{ j }} publish-charm
    fi
    if [ "${PUBLISH_SNAP:-false}" = "true" ]; then
        {{ j }} publish-snap
    fi
    if [ "${PUBLISH_ROCK:-false}" = "true" ]; then
        {{ j }} publish-rock
    fi
    if [ "${PUBLISH_PYTHON:-false}" = "true" ]; then
        {{ j }} publish-python
    fi

# publish a charm to CharmHub
[private]
publish-charm:
    #!/usr/bin/env bash
    set -euo pipefail

    channel="${CHARM_CHANNEL:-latest}"
    channel="$channel/edge"
    echo "publishing charm(s) to channel: $channel"


    charm=$(ls *.charm 2>/dev/null | head -n 1)
    if [ -z "$charm" ]; then
        echo "::error::No charm file found to publish"
        exit 1
    fi

    charm_name=$(yq -r '.name' charmcraft.yaml)

    echo "Uploading $charm"
    revision=$(charmcraft upload "$charm" --format json | yq -r '.revision')
    echo "Releasing $charm_name revision $revision to $channel"
    charmcraft release "$charm_name" --revision "$revision" --channel "$channel"

# publish a snap to the Snap Store
[private]
publish-snap:
    #!/usr/bin/env bash
    set -euo pipefail

    release_channel="${SNAP_TRACK:-latest}/edge"

    snap=$(ls *.snap 2>/dev/null | head -n 1)
    if [ -z "$snap" ]; then
        echo "::error::No snap file found to publish"
        exit 1
    fi

    echo "Publishing $snap to $release_channel"
    snapcraft upload "$snap" --release "$release_channel"

# publish a rock to a container registry
[private]
publish-rock:
    #!/usr/bin/env bash
    set -euo pipefail

    image_name=$(yq -r '.name' rockcraft.yaml)
    version=$(yq -r '.version' rockcraft.yaml)
    prefix="ghcr.io/canonical/${image_name}"

    read -r -a ARCH_LIST <<< "${ROCK_ARCHITECTURES:-amd64}"

    for arch in "${ARCH_LIST[@]}"; do
        rock_file=$(ls *_"${arch}".rock 2>/dev/null | head -n 1)
        if [ -z "$rock_file" ]; then
            echo "::error::No rock file found for architecture: $arch"
            exit 1
        fi

        echo "importing $rock_file as ${prefix}:${version}-${arch}"
        sudo rockcraft.skopeo --insecure-policy copy \
            oci-archive:"$rock_file" \
            docker-daemon:"${prefix}:${version}-${arch}"
        docker push "${prefix}:${version}-${arch}"
    done

    # Build and push a multi-arch manifest list pointing at the per-arch images.
    echo "Creating multi-arch manifest: ${prefix}:${version}"
    MANIFEST_ARGS=()
    for arch in "${ARCH_LIST[@]}"; do
        MANIFEST_ARGS+=("${prefix}:${version}-${arch}")
    done
    docker manifest create "${prefix}:${version}" "${MANIFEST_ARGS[@]}"
    docker manifest push "${prefix}:${version}"

    echo "creating latest manifest: ${prefix}:latest"
    docker manifest create "${prefix}:latest" "${MANIFEST_ARGS[@]}"
    docker manifest push "${prefix}:latest"

# publish a package to PyPI
[private]
publish-python: install-python
    #!/usr/bin/env bash
    set -euo pipefail

    uv publish
