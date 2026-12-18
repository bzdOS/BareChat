import 'dart:async';

import 'package:flutter/material.dart';

import 'package:barechat/barechat/domain/startup_progress.dart';
import 'package:barechat/l10n/l10n.dart';

/// purpose: Shows "done / total" of the core's room probes while the core
///   reports a total above zero; draws nothing otherwise. Polls [source].
class BCStartupProgressLabel extends StatefulWidget {
  final StartupProgressSource source;
  final Duration interval;
  const BCStartupProgressLabel({
    super.key,
    required this.source,
    this.interval = const Duration(milliseconds: 500),
  });

  @override
  State<BCStartupProgressLabel> createState() => _BCStartupProgressLabelState();
}

class _BCStartupProgressLabelState extends State<BCStartupProgressLabel> {
  BCStartupProgress _progress = BCStartupProgress.none;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(widget.interval, (_) => _refresh());
  }

  Future<void> _refresh() async {
    final next = await widget.source.readStartupProgress();
    if (mounted) setState(() => _progress = next);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_progress.roomsTotal <= 0) return const SizedBox.shrink();
    return Text(
      L10n.of(context).startupProgressRooms(_progress.roomsDone, _progress.roomsTotal),
      style: Theme.of(context).textTheme.labelSmall,
    );
  }
}
