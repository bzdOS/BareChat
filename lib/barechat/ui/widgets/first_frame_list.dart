// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// MODULE: lib/barechat/ui/widgets/first_frame_list.dart
// PURPOSE: a reversed list whose first frame builds only the rows near the
//   viewport; the wide cache around it is filled by the next frame.
// SCOPE: the message list of a room.
// INTENT: rows far off screen are wanted (a screen reader needs them built),
//   but building them in the frame that opens the room makes that frame a
//   visible stall.
// END_AI_HEADER

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

// START_FIRST_FRAME_LIST
// purpose: a reversed ListView.builder with the default cache extent for one
//   frame, then [cacheExtent]. A new [generation] starts over.
// input: as ListView.builder; rows built by the first frame are not built again
//   by the second.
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
  bool _wide = false;

  /// Kept between the two frames: a new delegate would build every row again.
  late SliverChildBuilderDelegate _delegate = _newDelegate();

  SliverChildBuilderDelegate _newDelegate() => SliverChildBuilderDelegate(
    widget.itemBuilder,
    childCount: widget.itemCount,
    findChildIndexCallback: widget.findChildIndexCallback,
  );

  @override
  void initState() {
    super.initState();
    _widenAfterFrame();
  }

  @override
  void didUpdateWidget(BCFirstFrameList oldWidget) {
    super.didUpdateWidget(oldWidget);
    _delegate = _newDelegate();
    if (oldWidget.generation != widget.generation) {
      _wide = false;
      _widenAfterFrame();
    }
  }

  void _widenAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _wide = true);
    });
  }

  @override
  Widget build(BuildContext context) => ListView.custom(
    controller: widget.controller,
    reverse: true,
    scrollCacheExtent: _wide
        ? ScrollCacheExtent.pixels(widget.cacheExtent)
        : null,
    padding: widget.padding,
    semanticChildCount: widget.itemCount,
    childrenDelegate: _delegate,
  );
}
