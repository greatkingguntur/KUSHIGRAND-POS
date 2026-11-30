import 'package:flutter_test/flutter_test.dart';
import 'package:kushigrand_pos/services/thermal_print_service.dart';

void main() {
  group('Thermal printer network destination validation', () {
    test('accepts RFC1918 private IPv4 printer addresses', () {
      expect(() => ThermalPrintService.validatePrivatePrinterAddress('10.0.0.25'), returnsNormally);
      expect(() => ThermalPrintService.validatePrivatePrinterAddress('172.20.1.80'), returnsNormally);
      expect(() => ThermalPrintService.validatePrivatePrinterAddress('192.168.1.100'), returnsNormally);
    });

    test('rejects public, loopback, malformed and hostname destinations', () {
      for (final host in ['8.8.8.8', '172.32.0.1', '127.0.0.1', 'printer.local', '192.168.1.999', '']) {
        expect(
          () => ThermalPrintService.validatePrivatePrinterAddress(host),
          throwsArgumentError,
          reason: 'Should reject $host',
        );
      }
    });
  });
}
