import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shonenx_extension_runtime/src/runtime/js/lnreader_html.dart';

void main() {
  test('LNReader HTML bridge accepts JSON messages from QuickJS', () {
    final bridge = LnReaderHtmlBridge();
    final root = bridge.handle(jsonEncode(['load', '<p>Text</p>']));
    final paragraph =
        (bridge.handle(jsonEncode(['select', root, 'p'])) as List).single;
    expect(bridge.handle(jsonEncode(['text', paragraph])), 'Text');
    expect(() => bridge.handle('{}'), throwsFormatException);
  });

  test('LNReader HTML bridge selects, reads and removes elements', () {
    final bridge = LnReaderHtmlBridge();
    final root = bridge.handle([
      'load',
      '<article><a class="novel" href="/book">Book</a><p>Text</p><script>ignored</script></article>',
    ]);
    final link = (bridge.handle(['select', root, 'a.novel']) as List).single;
    expect(bridge.handle(['attr', link, 'href']), '/book');
    expect(bridge.handle(['text', link]), 'Book');
    expect(bridge.handle(['matches', link, '.novel']), isTrue);
    final parent = bridge.handle(['parent', link]);
    final script = (bridge.handle(['select', parent, 'script']) as List).single;
    bridge.handle(['remove', script]);
    expect(bridge.handle(['html', parent]), isNot(contains('ignored')));
    bridge.clear();
    expect(bridge.handle(['text', link]), isNull);
  });
}
