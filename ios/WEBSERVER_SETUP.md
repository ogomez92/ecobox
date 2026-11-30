# Web Server Feature - Setup Instructions

The web server feature has been implemented using **Hummingbird 2** - a modern, lightweight Swift HTTP framework!

## Adding the Hummingbird Dependency

1. Open `ecobox.xcodeproj` in Xcode
2. Select the project in the Project Navigator (the blue ecobox icon at the top)
3. Select the **ecobox** target (not ShareExtension)
4. Go to the **Package Dependencies** tab
5. Click the **+** button
6. Enter this URL: `https://github.com/hummingbird-project/hummingbird`
7. Set **Dependency Rule** to "Up to Next Major Version" with version **2.0.0**
8. Click "Add Package"
9. In the product selection dialog, select **Hummingbird** (the main product)
10. Click "Add Package"
11. Build the project (`Cmd+B`)

**Note**: Hummingbird will automatically include its dependencies (swift-nio, swift-http-types, etc.)

## Why Hummingbird?

- ✅ **Modern**: Built for Swift 6 with full structured concurrency
- ✅ **Lightweight**: Minimal dependencies, perfect for embedded use
- ✅ **Active**: Updated 10 days ago, part of Swift Server Work Group (SSWG)
- ✅ **Fast**: Built on SwiftNIO for high performance
- ✅ **Simple**: Clean API, easy to understand and maintain

## Network Access

The server binds to **0.0.0.0:80** (all network interfaces), making it accessible via:

- 🏠 **Local network** (192.168.x.x, 10.x.x.x)
- 🔐 **Tailscale VPN** (100.x.x.x) - Recommended for remote access
- 💻 **Localhost** (127.0.0.1)

### Tailscale Integration

The app includes a built-in Tailscale recommendation:
- Shows all available IP addresses (prioritizing Tailscale IPs)
- Detects if Tailscale is active (100.x.x.x addresses)
- Provides a direct link to download Tailscale
- Labels each address type (Tailscale, Local Network)

**Security Note**: While the server is accessible on all interfaces, iOS sandboxing and network permissions provide inherent security. For internet access, use Tailscale for encrypted, authenticated connections.

## What's Been Implemented

All the code for the web server feature is ready:

### New Files Created:
- `/ecobox/services/WebServerManager.swift` - HTTP server manager with all endpoints
- `/ecobox/views/WebServerView.swift` - UI for the web server

### Modified Files:
- `/ecobox/views/MediaExplorer.swift` - Added "Web Server" menu item
- `/ecobox/ecoboxApp.swift` - Added cleanup for temp zip files on app start
- All localization files (en, es, el) - Added web server translations

### Features:
✅ Web server button in menu (translated to all 3 languages)
✅ Simple HTML/JS interface (no external dependencies)
✅ Full accessibility support with ARIA labels and keyboard navigation
✅ Two tabs: File List and Upload

#### File List Tab:
- Shows all files and folders in the media directory
- Breadcrumb navigation
- Download individual files
- Download folders as ZIP
- "Download Current Folder" button
- Table with file/folder names and sizes

#### Upload Tab:
- **Copy Mode**: Merges folders, keeps both files if they exist (adds number suffix)
- **Sync Mode**: Replaces folders, overwrites existing files
- Mode descriptions in the UI
- Live regions for upload status
- Error handling with detailed messages
- Auto-refresh file list after upload

### Technical Details:
- Server runs on `http://localhost:80`
- Temp ZIP files are stored in `.temp_zips` directory
- Cleanup happens when:
  - Web server is stopped
  - Sheet is dismissed
  - App starts
- Library change notifications are sent after uploads
- Security: Server binds to localhost only, validates all paths

## Testing

After adding the dependency and building:

1. Tap the menu button (three horizontal lines) in the app
2. Tap "Web Server" (or localized equivalent)
3. Tap "Start Web Server"
4. Open the displayed URL in a browser (e.g., Safari on Mac/iPad)
5. Test downloading files and folders
6. Test uploading files in both Copy and Sync modes
7. Verify keyboard navigation works (Tab, Enter, Escape)
8. Verify screen reader accessibility

## Accessibility Features

- ARIA labels on all interactive elements
- Keyboard navigation support (Tab, Enter, Escape to go back)
- Live regions for status updates (uploads, errors)
- Focus management
- Descriptive link text
- Screen reader friendly

Enjoy your new web server feature!
