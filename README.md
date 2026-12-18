# No Ad Office

无广告、纯离线的手机端文档查看器（Flutter），支持 **PDF、Word (`doc/docx`)、Excel (`xls/xlsx`)、CSV、PPT (`ppt/pptx`)、CAD (`dwg/dxf/dwt/dws`)**。

## 下载安装

- **Android (arm64-v8a，v1.2.2，10.6 MB)**：[NoAdOffice-V2-arm64.apk](release/NoAdOffice-V2-arm64.apk)

## 本地构建

```bash
flutter pub get
flutter test
flutter build apk --release --split-per-abi --obfuscate --split-debug-info=build/symbols
```
