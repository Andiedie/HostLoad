#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p build
compile() {
    name=$1
    shift
    xcrun swiftc -swift-version 5 -whole-module-optimization -Onone -warnings-as-errors "$@" "Tests/${name}Tests.swift" -o "build/$name-tests"
}
ui="Sources/Appearance.swift Sources/Collector.swift Sources/Dashboard.swift Sources/Panel.swift Sources/Settings.swift Sources/SettingsWindow.swift"
compile Monitor Sources/Monitor.swift
build/Monitor-tests
compile Collector Sources/Collector.swift
build/Collector-tests
compile Settings $ui
build/Settings-tests --offscreen
compile Dashboard -DHOSTLOAD_DASHBOARD_TESTS $ui
build/Dashboard-tests
compile LiveLocal $ui Sources/Monitor.swift
build/LiveLocal-tests
sh build.sh
cmp LICENSE build/HostLoad.app/Contents/Resources/LICENSE.txt
cmp NOTICE.md build/HostLoad.app/Contents/Resources/NOTICE.md
codesign --verify --strict --verbose=2 build/HostLoad.app