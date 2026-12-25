import 'html_dom_bridge.dart';

/// Backward-compatible alias backed by the shared [HtmlDomBridge].
class LnReaderHtmlBridge extends HtmlDomBridge {
  LnReaderHtmlBridge({super.maxDocuments = 8});
}
