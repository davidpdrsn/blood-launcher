set shell := ["/usr/bin/env", "-u", "DEVELOPER_DIR", "-u", "SDKROOT", "bash", "-euo", "pipefail", "-c"]

default:
    @just --list

build:
    blood build

release:
    blood build --release

bundle: release
    #!/bin/bash
    set -euo pipefail
    app="target/Blood Launcher.app"
    identity='Apple Development: David Pedersen (65X87NL8ZH)'
    rm -rf "$app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    cp blood_launcher "$app/Contents/MacOS/blood-launcher"
    cp Support/Info.plist "$app/Contents/"
    /usr/bin/rsync -a --exclude Info.plist --exclude BloodLauncher.icon Support/ "$app/Contents/Resources/"
    xcrun actool --compile "$app/Contents/Resources" --platform macosx --target-device mac \
        --minimum-deployment-target 15.0 --app-icon BloodLauncher \
        --output-partial-info-plist target/icons.plist Support/BloodLauncher.icon
    /usr/libexec/PlistBuddy -c 'Merge target/icons.plist' "$app/Contents/Info.plist"
    codesign --force --timestamp=none --sign "$identity" "$app"
    codesign --verify --strict "$app"
    codesign -d -r- "$app"

install: bundle
    #!/bin/bash
    set -euo pipefail
    name="Blood Launcher.app"
    app="/Applications/$name"
    process='^/Applications/Blood Launcher[.]app/Contents/MacOS/blood-launcher( |$)'
    stage=$(mktemp -d /Applications/.blood-launcher.XXXXXXXX)
    ditto "target/$name" "$stage/$name"
    codesign --verify --strict "$stage/$name"
    if [[ -e "$app" ]]; then
        if [[ $(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist") != dev.davidpdrsn.blood-launcher ]]; then
            echo "Another app already owns $app" >&2
            rm -rf "$stage"
            exit 1
        fi
        if pgrep -q -f "$process"; then
            pkill -f "$process"
            for i in {1..50}; do
                pgrep -q -f "$process" || break
                sleep 0.1
            done
            if pgrep -q -f "$process"; then
                echo "Blood Launcher is still running. Quit it before installing." >&2
                rm -rf "$stage"
                exit 1
            fi
        fi
        mv "$app" "$stage/previous.app"
    fi
    if ! mv "$stage/$name" "$app" || ! open -gn "$app" || ! (sleep 3 && pgrep -f "$process"); then
        echo "Could not start Blood Launcher. Check $stage for the previous bundle." >&2
        exit 1
    fi
    rm -rf "$stage"

render scene="apps" *flags: build
    @mkdir -p target/captures
    ./blood_launcher --scene {{quote(scene)}} {{flags}} --snap target/captures/{{quote(scene)}}.png

verify: bundle
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p target/captures
    for scene in empty apps window appearance screen-saver sleep installed long no-match emoji emoji-search emoji-empty clipboard clipboard-pdf clipboard-files clipboard-actions clipboard-types clipboard-empty; do
        "target/Blood Launcher.app/Contents/MacOS/blood-launcher" --scene "$scene" --snap "target/captures/$scene.png"
    done
