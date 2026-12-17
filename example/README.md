# media_manager_example

Demonstrates how to use the `media_manager` plugin.

## What it shows

- Platform version and permission status (storage permission + Android "All files access")
- Paginated tabs for Images, Videos, Audio, Documents and Archives
- On-disk thumbnails (`getThumbnail` → `Image.file`) with infinite scroll
- Directory browser (`getDirectories` / `getDirectoryContents`) with recursive navigation
- Clearing the thumbnail cache

## Run

```bash
flutter pub get
flutter run
```

On Android 11+ grant "All files access" from the app header button to make
archives and documents in `Download/` visible. On iOS the photo-library
permission dialog is shown on first access.
