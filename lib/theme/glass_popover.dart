import 'dart:math';
import 'dart:ui';

import 'package:flutter/services.dart';

import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'baked_paint.dart';

/// The frosted panel the companion menu and every picker open in: it fades
/// in, settles from a little smaller and unfolds from its [alignment] edge.
class GlassPopoverPanel extends StatelessWidget {
  const GlassPopoverPanel({
    super.key,
    required this.animation,
    required this.child,
    this.width,
    this.radius = 20,
    this.alignment = Alignment.topCenter,
  });

  final Animation<double> animation;
  final Widget child;
  final double? width;
  final double radius;

  /// Where it grows from: the top edge when it opens downwards.
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final accent = Theme.of(context).colorScheme.primary;
    final r = BorderRadius.circular(radius);
    final unfold = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutBack,
      reverseCurve: Curves.easeInCubic,
    );
    return FadeTransition(
      opacity: CurvedAnimation(
        parent: animation,
        curve: const Interval(0, 0.5),
      ),
      child: ScaleTransition(
        alignment: alignment,
        scale: Tween(begin: 0.92, end: 1.0).animate(unfold),
        child: Container(
          width: width,
          decoration: BoxDecoration(
            borderRadius: r,
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(
                  alpha: Theme.of(context).brightness == Brightness.dark
                      ? 0.35
                      : 0.1,
                ),
                blurRadius: 30,
                offset: const Offset(0, 14),
              ),
              BoxShadow(
                color: accent.withValues(alpha: 0.18),
                blurRadius: 40,
                spreadRadius: -6,
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: r,
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
              child: DecoratedBox(
                decoration: BakedDecoration(
                  BoxDecoration(
                    borderRadius: r,
                    color: palette.glass,
                    border: Border.all(color: palette.glassBorder),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        accent.withValues(alpha: 0.14),
                        ...palette.glassSheen,
                      ],
                    ),
                  ),
                  // It unfolds on opening: one picture, stretched.
                  stretch: const Size(96, 192),
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: SizeTransition(
                    sizeFactor: CurvedAnimation(
                      parent: animation,
                      curve: const Interval(0, 0.7, curve: Curves.easeOutCubic),
                      reverseCurve: Curves.easeInCubic,
                    ),
                    alignment: alignment,
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// [child] arriving a little after the row above it, as row [index]:
/// [step] of the animation later for each row, no later than [latest].
Widget glassStagger(
  Animation<double> animation,
  int index,
  Widget child, {
  double step = 0.06,
  double latest = 0.55,
}) {
  final start = (0.15 + index * step).clamp(0.0, latest);
  final a = CurvedAnimation(
    parent: animation,
    curve: Interval(
      start,
      (start + 0.45).clamp(0.0, 1.0),
      curve: Curves.easeOutCubic,
    ),
  );
  return FadeTransition(
    opacity: a,
    child: SlideTransition(
      position: Tween(
        begin: const Offset(0, -0.25),
        end: Offset.zero,
      ).animate(a),
      child: child,
    ),
  );
}

/// One choice in a [GlassSelect].
class GlassOption<T> {
  const GlassOption(this.value, this.label, {this.leading});

  final T value;
  final String label;

  /// Shown before the label, e.g. a colour orb.
  final Widget? leading;
}

/// A picker that opens the same glass menu as the companion switcher, a
/// little more compact: the chosen option sits tinted with the accent, and
/// the rest lift under the pointer.
class GlassSelect<T> extends StatefulWidget {
  const GlassSelect({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    this.label,
    this.width,
    this.minWidth,
    this.placeholder,
    this.pill = false,
    this.active,
    this.searchHint,
  });

  final T value;
  final List<GlassOption<T>> options;
  final ValueChanged<T>? onChanged;

  /// A small caption above the button, like a field label.
  final String? label;

  /// The button's width; it fits its widest option when null.
  final double? width;

  /// The least it gets when it fits its option, so pickers stacked in a
  /// column line up whatever they show.
  final double? minWidth;

  /// Shown while [value] matches no option (a "More" button).
  final String? placeholder;

  /// A rounder chip that tints with the accent while an option is chosen,
  /// to sit in a row with other chips.
  final bool pill;

  /// Whether a [pill] tints; by default it does while an option matches
  /// [value]. A filter turns it off for its "All" option.
  final bool? active;

  /// Adds a search field above the options (the hint is its placeholder),
  /// for a list too long to scan.
  final String? searchHint;

  @override
  State<GlassSelect<T>> createState() => _GlassSelectState<T>();
}

class _GlassSelectState<T> extends State<GlassSelect<T>>
    with SingleTickerProviderStateMixin {
  final _portal = OverlayPortalController();
  final _link = LayerLink();
  final _anchor = GlobalKey();
  final _tapGroup = Object();
  late final _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 340),
    reverseDuration: const Duration(milliseconds: 160),
  );

  static const _rowHeight = 38.0;
  static const _padding = 6.0;
  static const _searchHeight = 46.0;

  final _query = TextEditingController();

  bool get _searchable => widget.searchHint != null;

  /// The options that match what was typed into the search field.
  List<GlassOption<T>> get _shown {
    final q = _query.text.trim().toLowerCase();
    if (q.isEmpty) return widget.options;
    return [
      for (final o in widget.options)
        if (o.label.toLowerCase().contains(q)) o,
    ];
  }

  bool get _open =>
      _portal.isShowing && _anim.status != AnimationStatus.reverse;

  @override
  void dispose() {
    _query.dispose();
    _anim.dispose();
    super.dispose();
  }

  void _toggle() => _open ? _close() : _show();

  void _show() {
    _query.clear();
    setState(_portal.show);
    _anim.forward(from: 0);
  }

  Future<void> _close() async {
    if (!_portal.isShowing) return;
    setState(() {});
    await _anim.reverse();
    if (mounted) setState(_portal.hide);
  }

  Future<void> _pick(T value) async {
    await _close();
    if (value != widget.value) widget.onChanged?.call(value);
  }

  GlassOption<T>? get _current {
    for (final o in widget.options) {
      if (o.value == widget.value) return o;
    }
    return null;
  }

  Widget _menu(BuildContext context) {
    final box = _anchor.currentContext?.findRenderObject() as RenderBox?;
    final screen = MediaQuery.sizeOf(context);
    final top = box?.localToGlobal(Offset.zero).dy ?? 0;
    final height = box?.size.height ?? 36;
    final shown = _shown;
    // A searchable list keeps the height of the whole list while typing, so
    // the panel does not jump about under the pointer.
    final full =
        widget.options.length * _rowHeight +
        _padding * 2 +
        (_searchable ? _searchHeight : 0);
    final below = screen.height - top - height - 16;
    final above = top - 16;
    // Downwards unless it fits better above.
    final down = below >= full || below >= above;
    final room = (down ? below : above) - 6;
    return Align(
      alignment: Alignment.topLeft,
      child: CompositedTransformFollower(
        link: _link,
        targetAnchor: down ? Alignment.bottomLeft : Alignment.topLeft,
        followerAnchor: down ? Alignment.topLeft : Alignment.bottomLeft,
        offset: Offset(-_padding, down ? 6 : -6),
        child: TapRegion(
          groupId: _tapGroup,
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): _close,
            },
            child: Focus(
              autofocus: !_searchable,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: (box?.size.width ?? 0) + _padding * 2,
                  // At least two rows' room, but never more than the
                  // whole list (a single option is shorter than two rows).
                  maxHeight: room.clamp(min(_rowHeight * 2, full), full),
                ),
                child: IntrinsicWidth(
                  child: GlassPopoverPanel(
                    animation: _anim,
                    radius: 16,
                    alignment: down
                        ? Alignment.topCenter
                        : Alignment.bottomCenter,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_searchable) _searchField(context),
                        Flexible(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(_padding),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (var i = 0; i < shown.length; i++)
                                  glassStagger(
                                    _anim,
                                    i,
                                    _OptionRow(
                                      key: ValueKey(shown[i].value),
                                      option: shown[i],
                                      selected: shown[i].value == widget.value,
                                      height: _rowHeight,
                                      onTap: () => _pick(shown[i].value),
                                    ),
                                  ),
                                if (shown.isEmpty)
                                  Padding(
                                    padding: const EdgeInsets.all(12),
                                    child: Text(
                                      'Nothing matches.',
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: context.palette.textMuted,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _searchField(BuildContext context) {
    final palette = context.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(_padding, _padding, _padding, 0),
      child: SizedBox(
        height: _searchHeight - _padding,
        child: TextField(
          controller: _query,
          autofocus: true,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) {
            // Enter picks the only match.
            final shown = _shown;
            if (shown.length == 1) _pick(shown.single.value);
          },
          style: TextStyle(fontSize: 14, color: palette.text),
          decoration: InputDecoration(
            isDense: true,
            hintText: widget.searchHint,
            hintStyle: TextStyle(fontSize: 14, color: palette.textMuted),
            prefixIcon: Icon(
              Icons.search_rounded,
              size: 18,
              color: palette.textMuted,
            ),
            filled: true,
            fillColor: palette.tile,
            contentPadding: const EdgeInsets.symmetric(vertical: 8),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: palette.glassBorder),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: palette.glassBorder),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(
                color: Theme.of(
                  context,
                ).colorScheme.primary.withValues(alpha: 0.6),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final current = _current;
    final enabled = widget.onChanged != null;
    final lit = widget.active ?? (widget.pill && current != null);
    final button = TapRegion(
      groupId: _tapGroup,
      onTapOutside: (_) => _close(),
      child: CompositedTransformTarget(
        link: _link,
        child: OverlayPortal(
          controller: _portal,
          overlayChildBuilder: _menu,
          child: GlassHover(
            onTap: enabled ? _toggle : null,
            builder: (context, hover) => AnimatedContainer(
              key: _anchor,
              duration: const Duration(milliseconds: 160),
              width: widget.width,
              height: 36,
              constraints: widget.minWidth == null
                  ? null
                  : BoxConstraints(minWidth: widget.minWidth!),
              padding: const EdgeInsets.only(left: 10, right: 6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(widget.pill ? 18 : 12),
                color: lit
                    ? Theme.of(
                        context,
                      ).colorScheme.primary.withValues(alpha: 0.2)
                    : hover || _open
                    ? palette.tile
                    : Colors.transparent,
                border: Border.all(
                  color: _open || lit
                      ? Theme.of(
                          context,
                        ).colorScheme.primary.withValues(alpha: 0.6)
                      : palette.glassBorder,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                // Past [minWidth], the option stays left and the arrow right.
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    fit: widget.width == null ? FlexFit.loose : FlexFit.tight,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (current?.leading case final leading?) ...[
                          leading,
                          const SizedBox(width: 8),
                        ],
                        Flexible(
                          child: Text(
                            current?.label ?? widget.placeholder ?? '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              color: enabled ? palette.text : palette.textMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  AnimatedRotation(
                    turns: _open ? 0.5 : 0,
                    duration: const Duration(milliseconds: 260),
                    curve: Curves.easeOutBack,
                    child: Icon(
                      Icons.expand_more_rounded,
                      size: 20,
                      color: palette.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final label = widget.label;
    if (label == null) return button;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 4),
          child: Text(
            label,
            style: TextStyle(fontSize: 12, color: palette.textMuted),
          ),
        ),
        button,
      ],
    );
  }
}

class _OptionRow<T> extends StatelessWidget {
  const _OptionRow({
    super.key,
    required this.option,
    required this.selected,
    required this.height,
    required this.onTap,
  });

  final GlassOption<T> option;
  final bool selected;
  final double height;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final accent = Theme.of(context).colorScheme.primary;
    return GlassHover(
      onTap: onTap,
      builder: (context, hover) => AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        height: height - 2,
        margin: const EdgeInsets.symmetric(vertical: 1),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          color: selected
              ? accent.withValues(alpha: 0.16)
              : hover
              ? palette.tile
              : Colors.transparent,
          border: Border.all(
            color: selected
                ? accent.withValues(alpha: 0.45)
                : hover
                ? palette.glassBorder
                : Colors.transparent,
          ),
        ),
        child: Row(
          children: [
            if (option.leading case final leading?) ...[
              leading,
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Text(
                option.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: palette.text,
                ),
              ),
            ),
            const SizedBox(width: 12),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 160),
              child: selected
                  ? Icon(
                      Icons.check_rounded,
                      key: const ValueKey('on'),
                      size: 16,
                      color: accent,
                    )
                  : const SizedBox(key: ValueKey('off'), width: 16),
            ),
          ],
        ),
      ),
    );
  }
}

/// Lifts a little and reports hover: a row of a glass menu. [lift] is how
/// much it grows; [opaque] takes taps on its empty parts too.
class GlassHover extends StatefulWidget {
  const GlassHover({
    super.key,
    required this.onTap,
    required this.builder,
    this.lift = 1.015,
    this.opaque = true,
  });

  final VoidCallback? onTap;
  final Widget Function(BuildContext context, bool hover) builder;
  final double lift;
  final bool opaque;

  @override
  State<GlassHover> createState() => _GlassHoverState();
}

class _GlassHoverState extends State<GlassHover> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final on = _hover && widget.onTap != null;
    return MouseRegion(
      cursor: widget.onTap == null
          ? SystemMouseCursors.basic
          : SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: widget.opaque ? HitTestBehavior.opaque : null,
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: on ? widget.lift : 1,
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          child: widget.builder(context, on),
        ),
      ),
    );
  }
}
