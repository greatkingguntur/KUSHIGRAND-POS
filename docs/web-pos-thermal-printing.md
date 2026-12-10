# Web POS thermal printing

Web Billing POS can send ESC/POS receipt bytes directly using one of these transports:

## Windows desktop (USB or LAN/Wi-Fi): QZ Tray

1. Install QZ Tray from the official QZ website on the Windows PC.
2. Install the thermal printer's Windows driver and confirm it appears in Windows Printers.
3. Keep QZ Tray running, open Funtastik Billing POS over HTTPS, complete a checkout and open the receipt.
4. Select **Windows USB / LAN (QZ Tray)**, choose **Connect printer**, approve QZ Tray's security prompt, and print a test ticket.
5. The selected Windows printer can be connected by USB or configured as a LAN printer in Windows.

QZ Tray must be installed and running on each Windows workstation. Without a production certificate/signing configuration, QZ Tray may display a security approval prompt. Do not approve unexpected print requests.

## Android Chrome: USB

1. Use Chrome on Android over HTTPS and connect a USB ESC/POS printer using a compatible USB OTG adapter.
2. Open the receipt and select **USB (WebUSB)**.
3. Choose the printer in the browser device picker and print a test ticket.

USB host/OTG support and printer USB interface compatibility vary by Android device and printer firmware.

## Android Chrome: Bluetooth LE

1. Use an ESC/POS printer that exposes the Nordic UART BLE service (service UUID `6e400001-b5a3-f393-e0a9-e50e24dcca9e` and write characteristic UUID `6e400002-b5a3-f393-e0a9-e50e24dcca9e`).
2. Open the receipt, select **Bluetooth LE (Nordic UART-compatible)**, choose the printer in the Bluetooth picker, and print a test ticket.

This BLE mode is not compatible with every BLE printer. Classic Bluetooth SPP is not exposed to browser JavaScript; use the Funtastik Android app's native Bluetooth printer settings for classic SPP printers.

## Fallback and limitations

- **Browser print** remains available for normal system printing.
- The Web POS currently sends basic ASCII-safe ESC/POS receipts (58mm/80mm line widths, totals, payment modes, feed and cut). Logo raster printing, QR/barcode rendering, printer status/cover sensors, cash-drawer kick and advanced character-code-page support are not included in this first web implementation.
- A successful send confirms data was handed to the transport; it does not prove that paper physically printed. Always verify the test ticket.
- Direct network socket printing is not available from browser JavaScript due browser network security restrictions. On Windows, configure the LAN printer in Windows and print through QZ Tray.
- Only use trusted local printers and keep QZ Tray / printer firmware up to date.
