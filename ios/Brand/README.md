# Иконка LostCloud

Начиная с 2.0 сохраняйте эту иконку во всех версиях приложения, пока владелец не попросит её изменить. Эталон — LostCloud.svg, белое облако с четырьмя диагональными вырезами на чёрном фоне. Скругление углов добавляет iOS.

Для обновления универсального ресурса Xcode из корня репозитория выполните команду с ImageMagick 7.

```sh
magick -density 384 ios/Brand/LostCloud.svg -resize 1024x1024 -alpha off -strip PNG24:ios/LostCloud/Assets.xcassets/AppIcon.appiconset/AppIcon.png
```
