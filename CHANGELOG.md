# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.1] - 2025-11-23

### Fixed
- Fixed ownership issue when NTFS compatdata folder is empty: the target directory now properly belongs to the actual user instead of root, preventing Steam from being unable to write to it

## [1.0.0] - 2025-01-18

### Added
- Initial release of Steam Proton NTFS Compatibility Helper
- Core bind mount functionality to redirect compatdata from NTFS to ext4
- `--label` option to specify custom disk labels
- `--list` option to display all available disks with labels and filesystems
- `--unmount` option to cleanly remove bind mounts
- `--dry-run` option to preview actions without execution
- `--no-copy` option to start with fresh compatdata (skip copying existing data)
- Automatic Steam process detection and graceful shutdown prompt
- NTFS filesystem verification with warnings for non-NTFS targets
- Interactive prompts with optional gum/fzf integration
- Fallback to basic bash select menus when gum/fzf unavailable
- Automatic ownership fixing for copied compatdata
- Comprehensive logging to `~/.local/share/gamingdisk_compat.log`
- Multi-disk support with isolated compatdata directories
- Complete English documentation (README.md)
- Complete French documentation (README-fr.md)
- MIT License
- Systemd service examples for automatic mounting
- Udev rules examples for auto-mount on device plug
- Comprehensive FAQ section
- Troubleshooting guide
- Installation instructions
- Safety features (data preservation, Steam detection, dry-run mode)

### Technical Details
- Bash 4.0+ compatible
- Uses bind mounts for transparent redirection
- Stores compatdata in `~/.local/share/Steam-Compat/{LABEL}_compatdata`
- Preserves original data with rsync (or cp fallback)
- Supports multiple Steam libraries on the same disk
- Automatic detection of steamapps folders (case-insensitive)

### Known Limitations
- Bind mounts are temporary and disappear on reboot (by design)
- Requires sudo/root privileges for mount operations
- Steam must be closed during mount/unmount operations

## Future Improvements (Planned)

- `--verbose` option for detailed output
- `--quiet` option for minimal output
- Enhanced exit codes for better scripting integration
- Automatic systemd service generator
- Configuration file support
- Progress bars for large data copies
- Backup/restore functionality
- Integration tests

---

[1.0.0]: https://github.com/Ikkitsuna/steam-ntfs-compat/releases/tag/v1.0.0
