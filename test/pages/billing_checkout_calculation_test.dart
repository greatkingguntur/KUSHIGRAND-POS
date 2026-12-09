import 'package:flutter_test/flutter_test.dart';
import 'package:kushigrand_pos/pages/billing_page.dart';

void main() {
  group('calculateBillingCartTaxPaise', () {
    test('rounds each tax-exclusive cart line like order creation', () {
      expect(
        calculateBillingCartTaxPaise(
          lineBaseAmountsPaise: [10, 10, 10],
          gstRateBasisPoints: 500,
          taxInclusive: false,
        ),
        3,
      );
    });

    test('rounds each tax-inclusive cart line like order creation', () {
      expect(
        calculateBillingCartTaxPaise(
          lineBaseAmountsPaise: [10, 10, 10],
          gstRateBasisPoints: 500,
          taxInclusive: true,
        ),
        0,
      );
    });
  });

  group('calculateBillingCheckoutDuePaise', () {
    test('does not add GST again when menu prices are tax-inclusive', () {
      expect(
        calculateBillingCheckoutDuePaise(
          subtotalPaise: 10500,
          taxPaise: 500,
          discountPaise: 0,
          serviceChargePaise: 0,
          taxInclusive: true,
          gstRateBasisPoints: 500,
        ),
        10500,
      );
    });

    test('applies discount and service charge to tax-inclusive total', () {
      expect(
        calculateBillingCheckoutDuePaise(
          subtotalPaise: 10500,
          taxPaise: 500,
          discountPaise: 1000,
          serviceChargePaise: 250,
          taxInclusive: true,
          gstRateBasisPoints: 500,
        ),
        9750,
      );
    });

    test('adds proportionally adjusted GST for tax-exclusive prices', () {
      expect(
        calculateBillingCheckoutDuePaise(
          subtotalPaise: 10000,
          taxPaise: 500,
          discountPaise: 1000,
          serviceChargePaise: 250,
          taxInclusive: false,
          gstRateBasisPoints: 500,
        ),
        9700,
      );
    });

    test('rejects negative values and discounts greater than subtotal', () {
      expect(
        calculateBillingCheckoutDuePaise(
          subtotalPaise: 10000,
          taxPaise: 500,
          discountPaise: 10001,
          serviceChargePaise: 0,
          taxInclusive: false,
          gstRateBasisPoints: 500,
        ),
        isNull,
      );
      expect(
        calculateBillingCheckoutDuePaise(
          subtotalPaise: 10000,
          taxPaise: 500,
          discountPaise: 0,
          serviceChargePaise: -1,
          taxInclusive: false,
          gstRateBasisPoints: 500,
        ),
        isNull,
      );
    });
  });
}
