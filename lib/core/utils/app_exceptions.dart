/// The user hit a limit of their plan (credits, workspaces). They can act
/// on it by upgrading or topping up, so it is shown, not reported.
class PlanLimitException implements Exception {
  const PlanLimitException(this.message);

  /// English detail for the upgrade prompt.
  final String message;

  @override
  String toString() => 'PlanLimitException: $message';
}
