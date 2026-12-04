#!/bin/zsh
# 编译 macOS 验证工具 verify_swift：App 内的核心识别代码（原样）+ harness + 枚举桩
set -e
APP="/Users/leo/Desktop/布迹/Buji/Features/Fabric/Recognition"
cd "$(dirname "$0")"
xcrun swiftc -O -o verify_swift \
  verify_swift.swift verify_main.swift verify_stubs.swift \
  "$APP/PatternRecognizer.swift" "$APP/PatternPrototypes.swift" "$APP/PatternCalibrator.swift" \
  "$APP/ColorAnalyzer.swift" "$APP/CGImageUtils.swift"
echo "built $(pwd)/verify_swift"
