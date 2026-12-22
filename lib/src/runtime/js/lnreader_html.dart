import 'dart:collection';
import 'dart:convert';

import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

/// Cheerio-compatible subset backed by the Dart HTML parser.
class LnReaderHtmlBridge {
  final _nodes = <int, dom.Node>{};
  final _ids = HashMap<dom.Node, int>.identity();
  int _nextId = 0;

  int _id(dom.Node node) => _ids.putIfAbsent(node, () {
    final id = _nextId++;
    _nodes[id] = node;
    return id;
  });

  List<int> _handles(Iterable<dom.Node> nodes) => nodes.map(_id).toList();

  void clear() {
    _nodes.clear();
    _ids.clear();
  }

  dynamic handle(dynamic raw) {
    final decoded = raw is String ? jsonDecode(raw) : raw;
    if (decoded is! List || decoded.isEmpty) {
      throw const FormatException('Invalid LNReader HTML bridge message');
    }
    final args = decoded;
    switch (args[0]) {
      case 'load':
        return _id(html.parse(args[1].toString()));
      case 'fragment':
        return _handles(html.parseFragment(args[1].toString()).children);
    }
    final node = _nodes[args[1]];
    if (node == null) return null;
    final element = node is dom.Element ? node : null;
    switch (args[0]) {
      case 'select':
        final selector = args[2].toString();
        return _handles(switch (node) {
          dom.Document document => document.querySelectorAll(selector),
          dom.Element element => element.querySelectorAll(selector),
          _ => const <dom.Element>[],
        });
      case 'text':
        return node is dom.Document ? node.documentElement?.text ?? '' : node.text ?? '';
      case 'html':
        return element?.innerHtml ??
            (node is dom.Document ? node.outerHtml : '');
      case 'outer':
        return element?.outerHtml ?? '';
      case 'setHtml':
        element?.innerHtml = args[2].toString();
        return null;
      case 'attr':
        return element?.attributes[args[2]];
      case 'setAttr':
        if (element != null) element.attributes[args[2].toString()] = args[3].toString();
        return null;
      case 'attrs':
        return element?.attributes.map(
          (key, value) => MapEntry(key.toString(), value),
        ) ?? <String, String>{};
      case 'tag':
        return element?.localName;
      case 'parent':
        return node.parent == null ? null : _id(node.parent!);
      case 'children':
        return _handles(node.nodes.whereType<dom.Element>());
      case 'next':
        final next = element?.nextElementSibling;
        return next == null ? null : _id(next);
      case 'prev':
        final prev = element?.previousElementSibling;
        return prev == null ? null : _id(prev);
      case 'remove':
        node.remove();
        return null;
      case 'matches':
        final matchSelector = args[2].toString();
        final parent = element?.parentNode;
        return switch (parent) {
          dom.Document document => document.querySelectorAll(matchSelector).contains(element),
          dom.Element container => container.querySelectorAll(matchSelector).contains(element),
          _ => false,
        };
      default:
        throw ArgumentError('Unknown LNReader HTML operation');
    }
  }

  void register(JavascriptRuntime runtime) {
    runtime.onMessage('lnReaderHtml', handle);
    final result = runtime.evaluate(_shim);
    if (result.isError) throw StateError(result.stringResult);
  }

  static const _shim = r'''
const lnReaderCheerio = (() => {
  const call = (...args) => sendMessage('lnReaderHtml', JSON.stringify(args));
  const unique = values => [...new Set(values.filter(v => v != null))];
  const asNode = id => ({
    __lnNode: id, name: call('tag', id), tagName: call('tag', id),
    attribs: call('attrs', id), type: 'tag'
  });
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
      return {get: i => i === undefined ? values : values[i], toArray: () => values, length: values.length};
    }
    find(selector) { return this.wrap(this.ids.flatMap(id => call('select', id, selector))); }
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
    children(selector) { const result = this.wrap(this.ids.flatMap(id => call('children', id))); return selector ? result.filter(selector) : result; }
    next(selector) { const result = this.wrap(this.ids.map(id => call('next', id))); return selector ? result.filter(selector) : result; }
    prev(selector) { const result = this.wrap(this.ids.map(id => call('prev', id))); return selector ? result.filter(selector) : result; }
    remove() { this.ids.forEach(id => call('remove', id)); return this; }
    hasClass(name) { return this.ids.some(id => (call('attr', id, 'class') || '').split(/\s+/).includes(name)); }
  }
  return {load: input => {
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
  }};
})();
''';
}
