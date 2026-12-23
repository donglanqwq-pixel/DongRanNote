import 'web/browser_clipboard_stub.dart'
    if (dart.library.js_interop) 'web/browser_clipboard_browser.dart'
    as suite;

void main() => suite.main();
