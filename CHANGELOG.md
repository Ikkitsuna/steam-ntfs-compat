# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.1.0] - 2025-12-26

### Added
- **Shader Cache Redirection**: Added support for redirecting the `shadercache` folder to the native Linux filesystem alongside `compatdata`. This significantly improves stability and performance for games with heavy shader compilation (e.g., Ace Combat 7, Elden Ring).
- **Advanced Auto-Cleanup**: The script now automatically removes problematic residual files before mounting:
  - `.lock` files (prevents Proton from hanging on subsequent launches)
  - Orphaned sockets (UNIX domain sockets)
  - Orphaned FIFOs (named pipes)
  - Detailed logging of cleaned files with counts
- **Enhanced Process Detection**: Now monitors and offers to terminate both `steam` and `wineserver` processes to ensure a clean mount environment
  - Graceful shutdown attempt with `SIGTERM` first
  - Automatic fallback to `SIGKILL` if processes resist
  - Post-termination verification
- **Disk Space Verification**: Automatic check before copying data with 20% safety margin for metadata
- **Mount Busy Detection**: Detects processes still using mount points before unmounting
  - Primary detection via `lsof` (verbose output with process names and PIDs)
  - Fallback to `fuser` if `lsof` is not available
  - Graceful degradation if neither tool is installed
- **Improved Error Handling**: Better error messages and multiple validation checkpoints throughout the mounting process
- **Post-Mount Verification**: Verifies that bind mounts are actually active after `mount --bind` command

### Enhanced
- **Dry-Run Mode**: Now fully functional across all operations (was partially implemented)
  - Shows size estimates for data copies
  - Displays all actions that would be performed without executing them
  - Safe to run without root privileges
- **Multi-Steamapps Support**: Interactive selection when multiple `steamapps` directories are detected on the same disk
- **NTFS Verification**: Enhanced filesystem type detection with user confirmation prompt for non-NTFS targets
- **Logging**: More detailed logs with operation counts and data sizes
- **User Ownership**: Improved handling of file ownership when running via `sudo` to ensure files belong to the actual user, not root

### Fixed
- **Critical**: Fixed `.lock` files causing games to fail restarting after crashes (especially Ace Combat 7)
- Fixed dry-run mode not preventing actual file operations
- Fixed missing fallback when `lsof` is not installed on the system
- Improved cleanup logic to count files before deletion (was counting after, always showing 0)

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
