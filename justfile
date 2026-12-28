default:
    @just --list

# Run the release and deploy tool tests, the core and gateway tests, then both lykta scripts against a simulated gateway
test:
    python3 -m unittest discover -s scripts/tests
    python3 -m unittest discover -s deploy/vps
    swift test --package-path Core
    swift test --package-path Gateway
    scripts/check-cli

# Run the gateway with LYKTA_* settings from the environment
gateway:
    swift run --package-path Gateway LyktaGateway

# Render layouts as PNGs: files, directories, inline JSON or - for stdin
[positional-arguments]
render *args:
    @scripts/render "$@"

# Compose the App Store screenshots into .local/screenshots, capturing the app only when its UI changed
screenshots:
    #!/usr/bin/env bash
    set -euo pipefail
    DEVELOPER_DIR=$(scripts/select-xcode)
    export DEVELOPER_DIR
    scripts/screenshots

# Build the gateway container image
image:
    docker build --tag lykta-gateway .

# Run the agents in evals/job.yaml on every eval task against a simulated phone, check what they showed and print their tokens and timings; options go to harbor run
[positional-arguments]
evals *args: image
    #!/usr/bin/env bash
    set -uo pipefail
    for arg in "$@"; do
        case $arg in --job-name* | --jobs-dir* | -o*) echo "just evals chooses its job's name and directory; run harbor run and scripts/eval-metrics directly to choose them." >&2; exit 2 ;; esac
    done
    env_file=${XDG_CONFIG_HOME:-$HOME/.config}/lykta/evals.env
    [ -f "$env_file" ] && set -- --env-file "$env_file" "$@"
    job=$(date +%Y-%m-%d__%H-%M-%S)
    harbor run --config evals/job.yaml --path evals/tasks --ak prompt_template_path=evals/prompt.md --jobs-dir .local/evals --job-name "$job" "$@"
    status=$?
    [ -d ".local/evals/$job" ] && scripts/eval-metrics ".local/evals/$job"
    exit $status

# Compile the app and its extensions for iOS, and the renderer for Mac Catalyst, without signing, with the Xcode in .xcode-version
ios:
    #!/usr/bin/env bash
    set -euo pipefail
    DEVELOPER_DIR=$(scripts/select-xcode)
    export DEVELOPER_DIR
    xcodebuild -project iOS/Lykta.xcodeproj -scheme Lykta -destination 'generic/platform=iOS' -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates CODE_SIGNING_ALLOWED=NO build
    xcodebuild -project iOS/Lykta.xcodeproj -scheme LyktaRender -destination 'generic/platform=macOS,variant=Mac Catalyst' -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates CODE_SIGNING_ALLOWED=NO build
