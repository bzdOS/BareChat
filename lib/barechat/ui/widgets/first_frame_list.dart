// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// MODULE: lib/barechat/ui/widgets/first_frame_list.dart
// PURPOSE: a reversed list whose first frame builds only the rows near the
//   viewport; the wide cache around it is filled a slice per frame.
// SCOPE: the message list of a room.
// INTENT: rows far off screen are wanted (a screen reader needs them built),
//   but building them in the frame that opens the room makes that frame a
//   visible stall.
// END_AI_HEADER

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, ScrollCacheExtent;

// START_FIRST_FRAME_LIST
// purpose: a reversed ListView.builder that starts with the default cache
//   extent and widens it by [_step] per frame up to [cacheExtent]. It starts
//   over for a new [generation] and when most of the rows are new (the list
//   was empty, or showed a short cached page before the server answered).
// input: as ListView.builder; rows already built are not built again by the
//   widening.
// sideEffects: schedules one frame per step.
// END_FIRST_FRAME_LIST
class BCFirstFrameList extends StatefulWidget {
  const BCFirstFrameList({
    super.key,
    required this.generation,
    required this.cacheExtent,
    required this.itemCount,
    required this.itemBuilder,
    this.findChildIndexCallback,
    this.controller,
    this.padding,
  });

  final Object generation;
  final double cacheExtent;
  final int itemCount;
  final NullableIndexedWidgetBuilder itemBuilder;
  final ChildIndexGetter? findChildIndexCallback;
  final ScrollController? controller;
  final EdgeInsetsGeometry? padding;

  @override
  State<BCFirstFrameList> createState() => _BCFirstFrameListState();
}

class _BCFirstFrameListState extends State<BCFirstFrameList> {
  /// Pixels of cache added per frame: a handful of message rows.
  static const double _step = 500;

  /// The cache extent in use; null is the framework's default.
  double? _extent;
  bool _stepQueued = false;

  /// What rows remember while they are away (an opened long message).
  final _rowStorage = PageStorageBucket();

  /// Kept between the widening frames: a new delegate would build every row again.
  late SliverChildBuilderDelegate _delegate = _newDelegate();

  SliverChildBuilderDelegate _newDelegate() => SliverChildBuilderDelegate(
    widget.itemBuilder,
    childCount: widget.itemCount,
    findChildIndexCallback: widget.findChildIndexCallback,
    addAutomaticKeepAlives: false,
  );

  @override
  void initState() {
    super.initState();
    _queueStep();
  }

  @override
  void didUpdateWidget(BCFirstFrameList oldWidget) {
    super.didUpdateWidget(oldWidget);
    _delegate = _newDelegate();
    // More rows added than there were: a page of older history (at most as
    // long as what is shown) keeps the cache it has, and its rows.
    final added = widget.itemCount - oldWidget.itemCount;
    if (oldWidget.generation != widget.generation ||
        added > oldWidget.itemCount) {
      _extent = null;
      _queueStep();
    }
  }

  void _queueStep() {
    if (_stepQueued) return;
    _stepQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _stepQueued = false;
      if (!mounted) return;
      final next = (_extent ?? RenderAbstractViewport.defaultCacheExtent) + _step;
      setState(() => _extent = math.min(next, widget.cacheExtent));
      if (next < widget.cacheExtent) _queueStep();
    });
  }

  @override
  Widget build(BuildContext context) => PageStorage(
    bucket: _rowStorage,
    child: ListView.custom(
      controller: widget.controller,
      reverse: true,
      scrollCacheExtent: _extent == null
          ? null
          : ScrollCacheExtent.pixels(_extent!),
      padding: widget.padding,
      semanticChildCount: widget.itemCount,
      childrenDelegate: _delegate,
    ),
  );
}
