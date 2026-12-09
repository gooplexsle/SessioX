#!/bin/zsh
set -euo pipefail
project_root="${0:A:h:h}"
source_icon="$project_root/Resources/AppIcon.png"
iconset_path="$project_root/.build/AppIcon.iconset"
output_icon="$project_root/Resources/AppIcon.icns"

if [[ ! -f "$source_icon" ]]; then
    printf '缺少图标源文件：%s\n' "$source_icon" >&2
    exit 1
fi

source_metadata="$(sips -g format -g pixelWidth -g pixelHeight -g hasAlpha "$source_icon")"
source_format="$(printf '%s\n' "$source_metadata" | awk '$1 == "format:" { print $2 }')"
icon_width="$(printf '%s\n' "$source_metadata" | awk '$1 == "pixelWidth:" { print $2 }')"
icon_height="$(printf '%s\n' "$source_metadata" | awk '$1 == "pixelHeight:" { print $2 }')"
icon_alpha="$(printf '%s\n' "$source_metadata" | awk '$1 == "hasAlpha:" { print $2 }')"
if [[ "$source_format" != "png" || "$icon_width" != "$icon_height" || "$icon_width" -lt 1024 || "$icon_alpha" != "yes" ]]; then
    printf '图标需要是至少 1024 × 1024、含透明通道的正方形 PNG。\n' >&2
    exit 1
fi

mkdir -p "$iconset_path"
for base_size in 16 32 128 256 512; do
    for scale in 1 2; do
        pixel_size=$((base_size * scale))
        scale_suffix=""
        if [[ "$scale" == "2" ]]; then scale_suffix="@2x"; fi
        sips -z "$pixel_size" "$pixel_size" "$source_icon" \
            --out "$iconset_path/icon_${base_size}x${base_size}${scale_suffix}.png" > /dev/null
    done
done
iconutil --convert icns --output "$output_icon" "$iconset_path"
printf '已生成应用图标：%s\n' "$output_icon"
