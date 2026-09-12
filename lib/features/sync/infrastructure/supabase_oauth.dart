import 'package:app_links/app_links.dart';
import 'package:forge/features/sync/application/auth/auth_ports.dart';
import 'package:forge/features/sync/domain/auth/oauth_flow.dart';
import 'package:url_launcher/url_launcher.dart';

// A public initializing formal would expose a private parameter name.
// ignore_for_file: prefer_initializing_formals

const String forgeOAuthRedirectUri = 'forge://auth/callback';

/// The OIDC `prompt` sent on every Google authorization.
///
/// Without it Google reuses whatever account the system browser is already
/// signed into and returns it without asking. The user then cannot choose a
/// different account at all: "Continue with Google" flashes the browser and
/// comes back as the previous account, and even signing out first does not help,
/// because the *browser's* Google session is untouched by Forge's sign-out.
///
/// `select_account` forces the chooser to appear even when exactly one account is
/// signed in, which is the only way a multi-account user can switch. Supabase
/// forwards the parameter to Google verbatim, so nothing changes server-side.
const String forgeGoogleAuthPrompt = 'select_account';

typedef ExternalUriLauncher = Future<bool> Function(Uri uri);

/// Builds Supabase's hosted Google authorization URL and opens it externally.
final class SupabaseGoogleAuthorizationLauncher
    implements OAuthAuthorizationLauncher {
  SupabaseGoogleAuthorizationLauncher({
    required Uri baseUrl,
    ExternalUriLauncher? launch,
  }) : _baseUrl = baseUrl,
       _launch = launch ?? _launchExternal;

  final Uri _baseUrl;
  final ExternalUriLauncher _launch;

  Uri authorizationUri(AuthorizationRequest request) {
    final Map<String, String> query = <String, String>{
      'provider': 'google',
      'redirect_to': request.redirectUri,
      'flow_type': 'pkce',
      'code_challenge': request.codeChallenge,
      'code_challenge_method': 's256',
      'prompt': forgeGoogleAuthPrompt,
      if (request.scopes.isNotEmpty) 'scopes': request.scopes.join(' '),
    };
    return _baseUrl
        .resolve('/auth/v1/authorize')
        .replace(queryParameters: query);
  }

  @override
  Future<bool> launchGoogle(AuthorizationRequest request) =>
      _launch(authorizationUri(request));

  static Future<bool> _launchExternal(Uri uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);
}

/// App-links adapter that rejects every URI except Forge's exact auth callback.
final class AppLinksOAuthCallbackSource implements OAuthCallbackSource {
  AppLinksOAuthCallbackSource({
    AppLinks? appLinks,
    this.redirectUri = forgeOAuthRedirectUri,
  }) : _appLinks = appLinks ?? AppLinks();

  final AppLinks _appLinks;
  final String redirectUri;

  @override
  Future<Uri?> initialCallback() async {
    final Uri? uri = await _appLinks.getInitialLink();
    return uri != null && accepts(uri) ? uri : null;
  }

  @override
  Stream<Uri> get callbacks => _appLinks.uriLinkStream.where(accepts);

  bool accepts(Uri uri) {
    final Uri expected = Uri.parse(redirectUri);
    if (uri.scheme != expected.scheme ||
        uri.host != expected.host ||
        uri.path != expected.path ||
        uri.hasPort ||
        uri.userInfo.isNotEmpty ||
        uri.fragment.isNotEmpty) {
      return false;
    }
    return uri.queryParameters.containsKey('code') ||
        uri.queryParameters.containsKey('error') ||
        uri.queryParameters.containsKey('error_code') ||
        uri.queryParameters.containsKey('error_description');
  }
}
