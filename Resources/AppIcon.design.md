# SessioX 应用图标

正式构建使用已提交的 `Resources/AppIcon.icns`。更新图标时，准备至少 1024 × 1024、含透明通道的正方形 `Resources/AppIcon.png`，然后在项目根目录运行脚本重新生成 ICNS。

```sh
zsh scripts/build-icon.sh
```

脚本会检查 PNG 格式、尺寸与透明通道，并生成含 16、32、64、128、256、512 和 1024 像素表示的 `Resources/AppIcon.icns`。提交图标更新前，检查源 PNG 和生成的 ICNS，确认图案完整、缩小后清晰且透明边缘正确。
