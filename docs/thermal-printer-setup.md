# Thermal printer setup

KUSHIGRAND POS supports ESC/POS thermal printers over paired Bluetooth
(classic Bluetooth SPP) and private-LAN TCP. The network path uses the
printer's raw ESC/POS socket, normally TCP port 9100. The app supports 58mm
and 80mm rolls.

## Bluetooth

1. Pair the printer from Android Settings > Bluetooth before opening the POS.
2. Sign in as an owner or manager and open Printers.
3. Select Bluetooth, refresh paired devices, select the printer and paper width.
4. Select Save and connect, then Print test ticket.
5. On Android 12+, allow Nearby devices permission for KUSHIGRAND POS.

This flow lists paired devices only; it does not scan for unpaired classic
Bluetooth printers. Pair new devices in Android Settings first.

## LAN / Wi-Fi

1. Connect the POS tablet and printer to the same trusted restaurant LAN.
2. Give the printer a stable private IPv4 address using the router's DHCP
   reservation or the printer's network configuration.
3. In Printers, select LAN / Wi-Fi and enter the printer IPv4 address.
4. Use the printer's configured raw printing port (usually 9100), select the
   paper width, save, and print a test ticket.

For safety, only RFC1918 private IPv4 destinations are accepted. The app does
not scan the network for printers. Do not expose the printer's raw TCP port to
the public internet.

## Billing and kitchen

Order details offer Thermal print for customer receipts. Kitchen tickets offer
Send to thermal printer. The existing system print/PDF option remains
available as a fallback.

A successful send confirms that the transport accepted the bytes; it cannot
prove that paper physically printed. Check the test ticket and printer status.
Bluetooth and LAN printing must be tested with the actual printer models,
paper widths, character sets, and cutter hardware before restaurant rollout.

## Compatibility

The printer must understand ESC/POS commands. Some low-cost printers do not
support every font, code page, cut, or formatting command. The first version
uses ASCII-safe Rs currency labels rather than assuming the printer supports
the Indian rupee glyph. Bluetooth printers must support classic SPP and be
paired by Android. USB and BLE-only printers are not covered by this version.
