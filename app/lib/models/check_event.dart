class CheckEvent {
  CheckEvent({required this.time, required this.title, required this.reason,
    this.acknowledgedAt, this.observation});
  final DateTime time;
  final String title;
  final String reason;
  DateTime? acknowledgedAt;
  /// Caregiver annotation, not a clinical ground-truth label.
  String? observation;
  bool get acknowledged => acknowledgedAt != null;
}
