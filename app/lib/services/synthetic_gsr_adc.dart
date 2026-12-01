/// A visual-only, deterministic ADC surrogate for synthetic profiles.
///
/// IMPORTANT: This does NOT reproduce the GSR module's ADC-to-microSiemens
/// transfer function and must NEVER be applied to real BLE sensor samples.
/// The 12-bit scale is solely for exercising the app's raw-GSR chart.
class SyntheticGsrAdc {
  const SyntheticGsrAdc._();

  static const int minAdc = 0;
  static const int maxAdc = 4095;

  static int? fromEda(double? edaUs, {required int tick}) {
    if (edaUs == null || !edaUs.isFinite || edaUs < 0) return null;
    // Fixed, deliberately fictitious mapping plus a small deterministic ripple.
    // '800' and '500' are arbitrary demo parameters, NOT calibration constants.
    final ripple = (tick * 17) % 31 - 15;
    final n = (800 + edaUs * 500 + ripple).round();
    return n.clamp(minAdc, maxAdc).toInt();
  }
}
