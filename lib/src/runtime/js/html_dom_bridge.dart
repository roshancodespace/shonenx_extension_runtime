import 'dart:collection';
import 'dart:convert';

import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

final _containsPattern = RegExp(r''':contains\((["']?)([^"')]+)\1\)''');
final _eqPattern = RegExp(r':eq\((-?\d+)\)');

/// Shared Cheerio-compatible DOM bridge backed by Dart's `package:html`.
///
/// Adds jQuery `:contains()`/`:eq()`/`:first`/`:last` handling, LRU document
/// eviction, common traversal helpers, and lazy JS node getters.
class HtmlDomBridge {
  final int maxDocuments;
  final Map<int, dom.Node> _nodes = {};
  final HashMap<dom.Node, int> _ids = HashMap<dom.Node, int>.identity();
  final LinkedHashMap<int, List<int>> _docNodes = LinkedHashMap();
  int _nextId = 0;

  HtmlDomBridge({this.maxDocuments = 8});

  int _id(dom.Node node, {int? docId}) => _ids.putIfAbsent(node, () {
        final id = _nextId++;
        _nodes[id] = node;
        if (docId != null) {
          _docNodes[docId]?.add(id);
        }
        return id;
      });

  List<int> _handles(Iterable<dom.Node> nodes, {int? docId}) =>
      nodes.map((n) => _id(n, docId: docId)).toList();

  void clear() {
    _nodes.clear();
    _ids.clear();
    _docNodes.clear();
  }

  void _evictIfNeeded() {
    while (_docNodes.length > maxDocuments) {
      final oldestDocId = _docNodes.keys.first;
      final ownedIds = _docNodes.remove(oldestDocId) ?? const [];
      for (final nodeId in ownedIds) {
        final node = _nodes.remove(nodeId);
        if (node != null) _ids.remove(node);
      }
      final doc = _nodes.remove(oldestDocId);
      if (doc != null) _ids.remove(doc);
    }
  }

  List<dom.Element> _queryWithPseudo(dom.Node root, String rawSelector) {
    final containsFilters = <String>[];
    var selector = rawSelector.trim().replaceAllMapped(_containsPattern, (m) {
      containsFilters.add(m.group(2) ?? '');
      return '';
    });

    int? eqIndex;
    final eqMatch = _eqPattern.firstMatch(selector);
    if (eqMatch != null) {
      eqIndex = int.tryParse(eqMatch.group(1)!);
      selector = selector.replaceFirst(_eqPattern, '');
    } else if (selector.endsWith(':first')) {
      eqIndex = 0;
      selector = selector.substring(0, selector.length - 6);
    } else if (selector.endsWith(':last')) {
      eqIndex = -1;
      selector = selector.substring(0, selector.length - 5);
    }

    final clean = selector.trim().isEmpty ? '*' : selector.trim();
    List<dom.Element> elements;
    try {
      elements = switch (root) {
        dom.Document doc => doc.querySelectorAll(clean),
        dom.Element el => el.querySelectorAll(clean),
        _ => const <dom.Element>[],
      };
    } catch (_) {
      return const [];
    }

    if (containsFilters.isNotEmpty) {
      elements = elements.where((el) {
        final text = el.text;
        return containsFilters.every(text.contains);
      }).toList();
    }

    if (eqIndex != null) {
      final idx = eqIndex < 0 ? elements.length + eqIndex : eqIndex;
      if (idx < 0 || idx >= elements.length) return const [];
      return [elements[idx]];
    }
    return elements;
  }

  dynamic handle(dynamic raw) {
    final decoded = raw is String ? jsonDecode(raw) : raw;
    if (decoded is! List || decoded.isEmpty) {
      throw const FormatException('Invalid HTML bridge message');
    }
    final op = decoded[0];
    if (op == 'parseEvents') {
      final events = <List<dynamic>>[];
      void visit(dom.Node node) {
        if (node is dom.Element) {
          final name = node.localName;
          events.add([
            'open',
            name,
            node.attributes.map(
              (key, value) => MapEntry(key.toString(), value),
            )
          ]);
          for (final child in node.nodes) {
            visit(child);
          }
          events.add(['close', name]);
        } else if (node is dom.Text) {
          events.add(['text', node.data]);
        } else if (node is dom.Comment) {
          events.add(['comment', node.data]);
        } else {
          for (final child in node.nodes) {
            visit(child);
          }
        }
      }

      visit(html.parse(decoded[1].toString()));
      return events;
    }
    if (op == 'load') {
      final doc = html.parse(decoded[1].toString());
      final docId = _id(doc);
      _docNodes[docId] = <int>[];
      _evictIfNeeded();
      return docId;
    }
    if (op == 'fragment') {
      return _handles(html.parseFragment(decoded[1].toString()).children);
    }

    final node = _nodes[decoded[1]];
    if (node == null) return null;
    final element = node is dom.Element ? node : null;

    switch (op) {
      case 'select':
        return _handles(_queryWithPseudo(node, decoded[2].toString()));
      case 'text':
        return node is dom.Document
            ? node.documentElement?.text ?? ''
            : node.text ?? '';
      case 'html':
        return element?.innerHtml ??
            (node is dom.Document ? node.outerHtml : '');
      case 'outer':
        return element?.outerHtml ?? '';
      case 'setHtml':
        element?.innerHtml = decoded[2].toString();
        return null;
      case 'attr':
        return element?.attributes[decoded[2]];
      case 'setAttr':
        if (element != null) {
          element.attributes[decoded[2].toString()] = decoded[3].toString();
        }
        return null;
      case 'attrs':
        return element?.attributes.map(
              (key, value) => MapEntry(key.toString(), value),
            ) ??
            <String, String>{};
      case 'tag':
        return element?.localName;
      case 'parent':
        return node.parent == null ? null : _id(node.parent!);
      case 'children':
        return _handles(node.nodes.whereType<dom.Element>());
      case 'contents':
        return _handles(node.nodes);
      case 'next':
        final next = element?.nextElementSibling;
        return next == null ? null : _id(next);
      case 'prev':
        final prev = element?.previousElementSibling;
        return prev == null ? null : _id(prev);
      case 'nextAll':
        final out = <dom.Element>[];
        var cur = element?.nextElementSibling;
        while (cur != null) {
          out.add(cur);
          cur = cur.nextElementSibling;
        }
        return _handles(out);
      case 'prevAll':
        final out = <dom.Element>[];
        var cur = element?.previousElementSibling;
        while (cur != null) {
          out.add(cur);
          cur = cur.previousElementSibling;
        }
        return _handles(out);
      case 'siblings':
        if (element == null || element.parent == null) return const <int>[];
        return _handles(
          element.parent!.children.where((c) => !identical(c, element)),
        );
      case 'closest':
        final target = decoded[2].toString();
        dom.Element? cur = element;
        while (cur != null) {
          if (_elementMatches(cur, target)) return _id(cur);
          cur = cur.parent;
        }
        return null;
      case 'addClass':
        element?.classes.addAll(
          decoded[2]
              .toString()
              .split(RegExp(r'\s+'))
              .where((c) => c.isNotEmpty),
        );
        return null;
      case 'removeClass':
        for (final cls in decoded[2].toString().split(RegExp(r'\s+'))) {
          element?.classes.remove(cls);
        }
        return null;
      case 'empty':
        if (element != null) {
          for (final child in List<dom.Node>.from(element.nodes)) {
            child.remove();
          }
        }
        return null;
      case 'index':
        if (element == null || element.parent == null) return -1;
        return element.parent!.children.indexOf(element);
      case 'remove':
        node.remove();
        return null;
      case 'matches':
        return element != null &&
            _elementMatches(element, decoded[2].toString());
      default:
        throw ArgumentError('Unknown HTML operation: $op');
    }
  }

  bool _elementMatches(dom.Element element, String selector) {
    final parent = element.parentNode;
    if (parent == null) return false;
    return _queryWithPseudo(parent, selector).contains(element);
  }

  void register(
    JavascriptRuntime runtime, {
    String channel = 'lnReaderHtml',
    String globalName = 'lnReaderCheerio',
  }) {
    runtime.onMessage(channel, handle);
    final result =
        runtime.evaluate(buildShim(channel: channel, globalName: globalName));
    if (result.isError) throw StateError(result.stringResult);
  }

  static String buildShim({
    String channel = 'lnReaderHtml',
    String globalName = 'lnReaderCheerio',
  }) =>
      shimTemplate
          .replaceAll('__CHANNEL__', channel)
          .replaceAll('__GLOBAL__', globalName);

  static const shimTemplate = r'''
const __GLOBAL__ = (() => {
  const call = (...args) => sendMessage('__CHANNEL__', JSON.stringify(args));
  const unique = values => [...new Set(values.filter(v => v != null))];
  const asNode = id => {
    const node = { __lnNode: id, type: 'tag' };
    Object.defineProperty(node, 'name', { enumerable: true, get: () => call('tag', id) });
    Object.defineProperty(node, 'tagName', { enumerable: true, get: () => call('tag', id) });
    Object.defineProperty(node, 'attribs', { enumerable: true, get: () => call('attrs', id) });
    return node;
  };
  class Selection {
    constructor(ids, root) {
      this.ids = unique(ids);
      this.root = root;
      this.length = this.ids.length;
      this.ids.forEach((id, i) => { this[i] = asNode(id); });
    }
    wrap(ids) { return new Selection(ids, this.root); }
    get(i) {
      if (i === undefined) return this.toArray();
      const id = this.ids[i < 0 ? this.length + i : i];
      return id == null ? undefined : asNode(id);
    }
    toArray() { return this.ids.map(asNode); }
    eq(i) { return this.wrap([this.ids[i < 0 ? this.length + i : i]]); }
    first() { return this.eq(0); }
    last() { return this.eq(-1); }
    slice(start, end) { return this.wrap(this.ids.slice(start, end)); }
    each(fn) { this.ids.every((id, i) => fn.call(asNode(id), i, asNode(id)) !== false); return this; }
    map(fn) {
      const values = this.ids.flatMap((id, i) => {
        const node = asNode(id);
        const value = fn.call(node, i, node);
        return value == null ? [] : value;
      });
      return { get: i => i === undefined ? values : values[i], toArray: () => values, length: values.length };
    }
    find(selector) { return this.wrap(this.ids.flatMap(id => call('select', id, selector) || [])); }
    filter(selector) {
      return this.wrap(this.ids.filter((id, i) => typeof selector === 'function'
        ? selector.call(asNode(id), i, asNode(id)) : call('matches', id, selector)));
    }
    not(selector) {
      const excluded = this.filter(selector).ids;
      return this.wrap(this.ids.filter(id => !excluded.includes(id)));
    }
    is(selector) { return this.filter(selector).length > 0; }
    text() { return this.ids.map(id => call('text', id)).join(''); }
    html(value) {
      if (value === undefined) return this.length ? call('html', this.ids[0]) : null;
      this.ids.forEach(id => call('setHtml', id, value)); return this;
    }
    attr(name, value) {
      if (value === undefined) {
        const result = this.length ? call('attr', this.ids[0], name) : null;
        return result == null ? undefined : result;
      }
      this.ids.forEach(id => call('setAttr', id, name, value)); return this;
    }
    prop(name) { return name === 'outerHTML' && this.length ? call('outer', this.ids[0]) : this.attr(name); }
    data(name) { return this.attr('data-' + name); }
    val() { return this.attr('value'); }
    parent(selector) { const result = this.wrap(this.ids.map(id => call('parent', id))); return selector ? result.filter(selector) : result; }
    children(selector) { const result = this.wrap(this.ids.flatMap(id => call('children', id) || [])); return selector ? result.filter(selector) : result; }
    contents() { return this.wrap(this.ids.flatMap(id => call('contents', id) || [])); }
    next(selector) { const result = this.wrap(this.ids.map(id => call('next', id))); return selector ? result.filter(selector) : result; }
    prev(selector) { const result = this.wrap(this.ids.map(id => call('prev', id))); return selector ? result.filter(selector) : result; }
    nextAll(selector) { const result = this.wrap(this.ids.flatMap(id => call('nextAll', id) || [])); return selector ? result.filter(selector) : result; }
    prevAll(selector) { const result = this.wrap(this.ids.flatMap(id => call('prevAll', id) || [])); return selector ? result.filter(selector) : result; }
    siblings(selector) { const result = this.wrap(this.ids.flatMap(id => call('siblings', id) || [])); return selector ? result.filter(selector) : result; }
    closest(selector) { return this.wrap(this.ids.map(id => call('closest', id, selector))); }
    addClass(name) { this.ids.forEach(id => call('addClass', id, name)); return this; }
    removeClass(name) { this.ids.forEach(id => call('removeClass', id, name)); return this; }
    empty() { this.ids.forEach(id => call('empty', id)); return this; }
    index() { return this.length ? call('index', this.ids[0]) : -1; }
    remove() { this.ids.forEach(id => call('remove', id)); return this; }
    hasClass(name) { return this.ids.some(id => (call('attr', id, 'class') || '').split(/\s+/).includes(name)); }
  }
  return {
    load: input => {
      const root = call('load', String(input));
      const $ = (selector, context) => {
        if (selector instanceof Selection) return selector;
        if (selector && selector.__lnNode != null) return new Selection([selector.__lnNode], root);
        if (Array.isArray(selector)) return new Selection(selector.map(n => n.__lnNode), root);
        if (typeof selector !== 'string') return new Selection([], root);
        if (selector.trim().startsWith('<')) return new Selection(call('fragment', selector), root);
        if (context) return $(context).find(selector);
        return new Selection(call('select', root, selector), root);
      };
      $.root = () => new Selection([root], root);
      $.html = node => node ? $(node).prop('outerHTML') : call('html', root);
      $.text = node => node ? $(node).text() : call('text', root);
      return $;
    }
  };
})();
''';
}
