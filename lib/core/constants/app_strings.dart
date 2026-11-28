class AppStrings {
  static const String appName = 'Clothes ERP';
  static const String firebaseInitError = 'Failed to initialize Firebase';

  /// Support WhatsApp number in international format without '+' or leading zeros
  /// (e.g. '201000000000'). Used for license activation requests.
  static const String supportWhatsAppNumber = String.fromEnvironment(
    'SUPPORT_WHATSAPP',
    defaultValue: '201553119778',
  );
}
