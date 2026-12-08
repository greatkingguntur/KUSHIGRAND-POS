/// Authentication entry-point policy for shared Android and Web POS.
abstract final class WebAuthPolicy {
  /// Browser workspaces authenticate as restaurant owners through Google.
  /// Native terminals retain their local staff PIN and pairing flows.
  static bool requiresGoogleOwnerSignIn({required bool isWeb}) => isWeb;
}
