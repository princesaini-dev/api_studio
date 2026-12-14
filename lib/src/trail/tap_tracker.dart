import 'dart:collection';

import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../presentation/widgets/api_studio_floating_button.dart';
import '../theme/api_inspector_theme.dart';
import 'activity_trail.dart';

/// A tapped control, as recorded in the activity trail.
@immutable
class TapTarget {
  /// The control's widget type, e.g. `ElevatedButton`.
  final String widgetType;

  /// Best human-readable label: visible text, tooltip or text-field label.
  final String? label;

  /// `Semantics(identifier:)` on or around the control.
  final String? identifier;

  /// The control's `ValueKey<String>`, if any.
  final String? key;

  const TapTarget({
    required this.widgetType,
    this.label,
    this.identifier,
    this.key,
  });

  /// One line for the trail, e.g. `Tapped "Place order" (ElevatedButton)`.
  String get message {
    final name = label ?? identifier ?? key;
    return name == null ? 'Tapped $widgetType' : 'Tapped "$name" ($widgetType)';
  }

  Map<String, Object?> toJson() => {
        'widget': widgetType,
        if (label != null) 'label': label,
        if (identifier != null) 'identifier': identifier,
        if (key != null) 'key': key,
      };
}

/// Records taps on controls into the [ActivityTrail], with no changes to
/// the app's widgets.
///
/// Listens on the global pointer route. On a tap (pointer up within touch
/// slop of where it went down) it hit-tests the position, walks the element
/// tree along the hit path and labels the nearest control. Taps on empty
/// space and inside API Studio's own screens are ignored. Internal.
class TapTracker {
  TapTracker._();

  static const int _maxLabelLength = 80;

  /// How far above the gesture detector a control may be: an
  /// ElevatedButton sits about 33 elements above its own GestureDetector.
  static const int _controlSearchDepth = 48;

  /// How far above a GestureDetector its InkWell may be.
  static const int _inkSearchDepth = 16;
  static const int _semanticsSearchDepth = 8;
  static const int _maxDescendantsVisited = 300;

  static bool _active = false;
  static final Map<int, ({Offset position, DateTime time, TapTarget? target})>
      _downs = {};

  static bool get isActive => _active;

  static void start() {
    if (_active) return;
    try {
      GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
      _active = true;
    } catch (_) {
      // No binding yet: tap tracking is optional.
    }
  }

  static void stop() {
    if (!_active) return;
    try {
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    } catch (_) {}
    _active = false;
    _downs.clear();
  }

  static void _onPointer(PointerEvent event) {
    try {
      if (event is PointerDownEvent) {
        if (event.kind == PointerDeviceKind.mouse &&
            event.buttons != kPrimaryButton) {
          return;
        }
        if (!ActivityTrail.isEnabled) return;
        // Resolved and timed at pointer down, as the user saw the screen:
        // by the time the pointer goes up, the tap's own effects may have
        // run (a Navigator push absorbs pointers at once) and been
        // recorded.
        _downs[event.pointer] = (
          position: event.position,
          time: DateTime.now(),
          target: describeTapAt(
            event.position,
            viewId: event.viewId,
            includeText: ActivityTrail.config?.recordTapText ?? true,
          ),
        );
      } else if (event is PointerUpEvent) {
        final down = _downs.remove(event.pointer);
        final target = down?.target;
        if (down == null || target == null || !ActivityTrail.isEnabled) {
          return;
        }
        if ((event.position - down.position).distance > kTouchSlop) return;
        ActivityTrail.record(
          category: 'tap',
          message: target.message,
          data: target.toJson(),
          timestamp: down.time,
        );
      } else if (event is PointerCancelEvent) {
        _downs.remove(event.pointer);
      }
    } catch (_) {
      // Tracking must never break input handling.
    }
  }

  /// Describes the control at [position] in the view [viewId], or `null`
  /// when nothing tappable is there.
  @visibleForTesting
  static TapTarget? describeTapAt(
    Offset position, {
    required int viewId,
    bool includeText = true,
  }) {
    final binding = WidgetsBinding.instance;
    final root = binding.rootElement;
    if (root == null) return null;

    final result = HitTestResult();
    binding.hitTestInView(result, position, viewId);
    final hit = HashSet<RenderObject>.identity();
    for (final entry in result.path) {
      final target = entry.target;
      // With its ancestors: a slide or transform passes the tap on to its
      // child without adding itself to the path.
      RenderObject? object = target is RenderObject ? target : null;
      while (object != null && hit.add(object)) {
        object = object.parent;
      }
    }
    if (hit.isEmpty) return null;

    final path = _deepestHitPath(root, hit);
    if (path.isEmpty) return null;
    if (path.any((e) =>
        e.widget is ApiInspectorTheme || e.widget is ApiStudioFloatingButton)) {
      return null;
    }

    final tapIndex = path.indexWhere((e) => _isTappable(e.widget));
    if (tapIndex < 0) return null;
    var targetIndex = _nearest(
            path, tapIndex, _controlSearchDepth, _isControl) ??
        _nearest(path, tapIndex, _inkSearchDepth, (w) => w is InkResponse) ??
        tapIndex;
    // A private implementation control (IconButton's `_IconButtonM3`)
    // stands for the public widget that built it.
    if (path[targetIndex].widget.runtimeType.toString().startsWith('_')) {
      targetIndex =
          _nearest(path, targetIndex + 1, 8, _isControl) ?? targetIndex;
    }
    final target = path[targetIndex];
    final widget = target.widget;

    return TapTarget(
      widgetType: widget.runtimeType.toString(),
      label: _clip(_ownLabel(widget, includeText) ??
          (includeText ? _descendantText(target) : null) ??
          _descendantTooltip(target)),
      identifier: _clip(_semanticsIdentifier(path, tapIndex, targetIndex) ??
          _descendantIdentifier(target)),
      key: _clip(_stringKey(path, tapIndex, targetIndex)),
    );
  }

  /// Index of the first element from [from] (up to [depth] levels above
  /// it) whose widget matches [test].
  static int? _nearest(
      List<Element> path, int from, int depth, bool Function(Widget) test) {
    final end = (from + depth).clamp(0, path.length);
    for (var i = from; i < end; i++) {
      if (test(path[i].widget)) return i;
    }
    return null;
  }

  /// The element path from the deepest element whose render object is in
  /// [hit], up to the root (deepest first).
  static List<Element> _deepestHitPath(Element root, Set<RenderObject> hit) {
    Element? deepest;
    var deepestDepth = -1;
    void visit(Element element, int depth) {
      final renderObject = element.renderObject;
      if (renderObject == null || !hit.contains(renderObject)) return;
      if (depth > deepestDepth) {
        deepest = element;
        deepestDepth = depth;
      }
      element.visitChildren((child) => visit(child, depth + 1));
    }

    visit(root, 0);
    final leaf = deepest;
    if (leaf == null) return const [];
    final path = <Element>[leaf];
    leaf.visitAncestorElements((ancestor) {
      path.add(ancestor);
      return true;
    });
    return path;
  }

  /// Widgets that react to a tap.
  static bool _isTappable(Widget w) =>
      _isControl(w) ||
      (w is InkResponse &&
          (w.onTap != null ||
              w.onLongPress != null ||
              w.onDoubleTap != null)) ||
      (w is GestureDetector &&
          (w.onTap != null ||
              w.onTapUp != null ||
              w.onLongPress != null ||
              w.onDoubleTap != null));

  /// Well-known controls: preferred over the gesture detector they contain,
  /// because they carry the label.
  static bool _isControl(Widget w) =>
      w is ButtonStyleButton ||
      w is IconButton ||
      w is FloatingActionButton ||
      w is MaterialButton ||
      w is RawMaterialButton ||
      w is CupertinoButton ||
      w is ListTile ||
      w is CheckboxListTile ||
      w is SwitchListTile ||
      w is RadioListTile ||
      w is Checkbox ||
      w is Switch ||
      w is Radio ||
      w is ActionChip ||
      w is ChoiceChip ||
      w is FilterChip ||
      w is InputChip ||
      w is PopupMenuItem ||
      w is PopupMenuButton ||
      w is DropdownButton ||
      w is DropdownMenuItem ||
      w is TextField ||
      w is Tab ||
      w is NavigationDestination;

  static String? _ownLabel(Widget w, bool includeText) {
    if (w is TextField) {
      // Never the typed value: only the field's label or hint.
      final decoration = w.decoration;
      return decoration?.labelText ?? decoration?.hintText;
    }
    if (w is IconButton) return w.tooltip;
    if (w is FloatingActionButton) return w.tooltip;
    if (w is NavigationDestination) return includeText ? w.label : w.tooltip;
    if (w is Tab && includeText) return w.text;
    return null;
  }

  static String? _semanticsIdentifier(
      List<Element> path, int tapIndex, int targetIndex) {
    final end = (targetIndex + _semanticsSearchDepth).clamp(0, path.length);
    for (var i = tapIndex; i < end; i++) {
      final w = path[i].widget;
      if (w is Semantics) {
        final id = w.properties.identifier;
        if (id != null && id.isNotEmpty) return id;
      }
    }
    return null;
  }

  static String? _stringKey(List<Element> path, int tapIndex, int targetIndex) {
    for (var i = targetIndex; i >= tapIndex; i--) {
      final key = path[i].widget.key;
      if (key is ValueKey<String>) return key.value;
    }
    return null;
  }

  static String? _descendantText(Element target) {
    final parts = <String>[];
    _visitDescendants(target, (w) {
      String? text;
      if (w is Text) {
        text = w.data ?? w.textSpan?.toPlainText();
      } else if (w is RichText) {
        text = w.text.toPlainText();
      } else if (w is EditableText) {
        return false; // never record what the user typed
      } else if (w is Icon) {
        return false; // an icon's glyph is text, but not a label
      }
      if (text != null) {
        final trimmed = text.trim();
        if (trimmed.isNotEmpty && parts.length < 3) parts.add(trimmed);
        return false; // a Text's own RichText would repeat it
      }
      return parts.length < 3;
    });
    return parts.isEmpty ? null : parts.join(' · ');
  }

  static String? _descendantTooltip(Element target) {
    String? found;
    _visitDescendants(target, (w) {
      if (found == null && w is Tooltip && (w.message?.isNotEmpty ?? false)) {
        found = w.message;
      }
      return found == null;
    });
    return found;
  }

  static String? _descendantIdentifier(Element target) {
    String? found;
    _visitDescendants(target, (w) {
      if (found == null && w is Semantics) {
        final id = w.properties.identifier;
        if (id != null && id.isNotEmpty) found = id;
      }
      return found == null;
    });
    return found;
  }

  /// Visits descendants of [root] depth-first. [visit] returns whether to
  /// descend into that widget's subtree.
  static void _visitDescendants(Element root, bool Function(Widget) visit) {
    var visited = 0;
    var stop = false;
    void walk(Element element) {
      if (stop) return;
      if (++visited > _maxDescendantsVisited) {
        stop = true;
        return;
      }
      if (visit(element.widget)) element.visitChildren(walk);
    }

    root.visitChildren(walk);
  }

  static String? _clip(String? value) {
    if (value == null) return null;
    final single = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (single.isEmpty) return null;
    return single.length <= _maxLabelLength
        ? single
        : '${single.substring(0, _maxLabelLength)}…';
  }
}
