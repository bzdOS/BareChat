// GENERATED — do not edit, run python3 scripts/gen_design_icons.py
// Source: schema/design_icons.xml

import 'dart:ui';

/// One icon of the design on its grid: outlines and solid parts.
class BCGlyph {
  final String name;
  final Path Function() stroke;
  final Path Function()? fill;
  const BCGlyph(this.name, this.stroke, [this.fill]);
}

abstract final class BCIcons {
  /// The stroke width on the grid.
  static const double strokeWidth = 1.75;
  static const double grid = 24;

  static const chat = BCGlyph('chat', _chatStroke);
  static const fleet = BCGlyph('fleet', _fleetStroke);
  static const hub = BCGlyph('hub', _hubStroke);
  static const network = BCGlyph('network', _networkStroke);
  static const sliders = BCGlyph('sliders', _slidersStroke);
  static const lock = BCGlyph('lock', _lockStroke, _lockFill);
  static const shield = BCGlyph('shield', _shieldStroke);
  static const shieldCheck = BCGlyph('shieldCheck', _shieldCheckStroke);
  static const key = BCGlyph('key', _keyStroke);
  static const clock = BCGlyph('clock', _clockStroke);
  static const history = BCGlyph('history', _historyStroke);
  static const qr = BCGlyph('qr', _qrStroke, _qrFill);
  static const phone = BCGlyph('phone', _phoneStroke);
  static const laptop = BCGlyph('laptop', _laptopStroke);
  static const monitor = BCGlyph('monitor', _monitorStroke);
  static const tablet = BCGlyph('tablet', _tabletStroke);
  static const terminal = BCGlyph('terminal', _terminalStroke);
  static const node = BCGlyph('node', _nodeStroke, _nodeFill);
  static const relay = BCGlyph('relay', _relayStroke);
  static const users = BCGlyph('users', _usersStroke);
  static const user = BCGlyph('user', _userStroke);
  static const spark = BCGlyph('spark', _sparkStroke, _sparkFill);
  static const git = BCGlyph('git', _gitStroke);
  static const archive = BCGlyph('archive', _archiveStroke);
  static const database = BCGlyph('database', _databaseStroke);
  static const trash = BCGlyph('trash', _trashStroke);
  static const eye = BCGlyph('eye', _eyeStroke);
  static const eyeOff = BCGlyph('eyeOff', _eyeOffStroke);
  static const pencil = BCGlyph('pencil', _pencilStroke);
  static const flag = BCGlyph('flag', _flagStroke);
  static const scale = BCGlyph('scale', _scaleStroke);
  static const book = BCGlyph('book', _bookStroke);
  static const sun = BCGlyph('sun', _sunStroke);
  static const bell = BCGlyph('bell', _bellStroke);
  static const search = BCGlyph('search', _searchStroke);
  static const plus = BCGlyph('plus', _plusStroke);
  static const minus = BCGlyph('minus', _minusStroke);
  static const send = BCGlyph('send', _sendStroke);
  static const clip = BCGlyph('clip', _clipStroke);
  static const image = BCGlyph('image', _imageStroke);
  static const sticker = BCGlyph('sticker', _stickerStroke);
  static const reply = BCGlyph('reply', _replyStroke);
  static const thread = BCGlyph('thread', _threadStroke);
  static const more = BCGlyph('more', _moreStroke, _moreFill);
  static const x = BCGlyph('x', _xStroke);
  static const check = BCGlyph('check', _checkStroke);
  static const chevR = BCGlyph('chevR', _chevRStroke);
  static const chevD = BCGlyph('chevD', _chevDStroke);
  static const chevL = BCGlyph('chevL', _chevLStroke);
  static const arrowR = BCGlyph('arrowR', _arrowRStroke);
  static const refresh = BCGlyph('refresh', _refreshStroke);
  static const download = BCGlyph('download', _downloadStroke);
  static const copy = BCGlyph('copy', _copyStroke);
  static const expand = BCGlyph('expand', _expandStroke);
  static const moon = BCGlyph('moon', _moonStroke);
  static const wifi = BCGlyph('wifi', _wifiStroke, _wifiFill);
  static const envelope = BCGlyph('envelope', _envelopeStroke);
  static const link = BCGlyph('link', _linkStroke);
  static const fingerprint = BCGlyph('fingerprint', _fingerprintStroke);
  static const zap = BCGlyph('zap', _zapStroke);
  static const file = BCGlyph('file', _fileStroke);
  static const box = BCGlyph('box', _boxStroke);
  static const route = BCGlyph('route', _routeStroke);
  static const gauge = BCGlyph('gauge', _gaugeStroke, _gaugeFill);
  static const compass = BCGlyph('compass', _compassStroke);
  static const flask = BCGlyph('flask', _flaskStroke);
  static const code = BCGlyph('code', _codeStroke);
  static const at = BCGlyph('at', _atStroke);
  static const external = BCGlyph('external', _externalStroke);
  static const info = BCGlyph('info', _infoStroke);
  static const battery = BCGlyph('battery', _batteryStroke, _batteryFill);
  static const hubd = BCGlyph('hubd', _hubdStroke, _hubdFill);

  static const List<BCGlyph> all = [
    chat,
    fleet,
    hub,
    network,
    sliders,
    lock,
    shield,
    shieldCheck,
    key,
    clock,
    history,
    qr,
    phone,
    laptop,
    monitor,
    tablet,
    terminal,
    node,
    relay,
    users,
    user,
    spark,
    git,
    archive,
    database,
    trash,
    eye,
    eyeOff,
    pencil,
    flag,
    scale,
    book,
    sun,
    bell,
    search,
    plus,
    minus,
    send,
    clip,
    image,
    sticker,
    reply,
    thread,
    more,
    x,
    check,
    chevR,
    chevD,
    chevL,
    arrowR,
    refresh,
    download,
    copy,
    expand,
    moon,
    wifi,
    envelope,
    link,
    fingerprint,
    zap,
    file,
    box,
    route,
    gauge,
    compass,
    flask,
    code,
    at,
    external,
    info,
    battery,
    hubd,
  ];
}

Path _chatStroke() => Path()
  ..moveTo(12, 4.5)
  ..cubicTo(16.7, 4.5, 20, 7.7, 20, 11.8)
  ..cubicTo(20, 15.9, 16.7, 19.1, 12, 19.1)
  ..cubicTo(10.9, 19.1, 9.8, 18.9, 8.8, 18.5)
  ..lineTo(4.5, 20)
  ..lineTo(5.7, 16.2)
  ..cubicTo(4.6, 15, 4, 13.5, 4, 11.8)
  ..cubicTo(4, 7.7, 7.3, 4.5, 12, 4.5)
  ..close();

Path _fleetStroke() => Path()
  ..moveTo(3.5, 7.5)
  ..cubicTo(3.5, 6.4, 4.4, 5.5, 5.5, 5.5)
  ..lineTo(9.5, 5.5)
  ..lineTo(11.5, 8)
  ..lineTo(18.5, 8)
  ..cubicTo(19.6, 8, 20.5, 8.9, 20.5, 10)
  ..lineTo(20.5, 17)
  ..cubicTo(20.5, 18.1, 19.6, 19, 18.5, 19)
  ..lineTo(5.5, 19)
  ..cubicTo(4.4, 19, 3.5, 18.1, 3.5, 17)
  ..lineTo(3.5, 7.5)
  ..close();

Path _hubStroke() => Path()
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(4, 4.5, 4.6, 12), const Radius.circular(1.4)))
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(9.7, 4.5, 4.6, 8), const Radius.circular(1.4)))
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(15.4, 4.5, 4.6, 15), const Radius.circular(1.4)));

Path _networkStroke() => Path()
  ..addOval(const Rect.fromLTWH(3.4, 9.4, 5.2, 5.2))
  ..addOval(const Rect.fromLTWH(14.9, 3.2, 5.2, 5.2))
  ..addOval(const Rect.fromLTWH(14.9, 15.6, 5.2, 5.2))
  ..moveTo(8.4, 10.8)
  ..lineTo(15.1, 7)
  ..moveTo(8.4, 13.2)
  ..lineTo(15.1, 17);

Path _slidersStroke() => Path()
  ..moveTo(4, 7.5)
  ..lineTo(13, 7.5)
  ..moveTo(17.5, 7.5)
  ..lineTo(20, 7.5)
  ..moveTo(4, 12)
  ..lineTo(7.5, 12)
  ..moveTo(12, 12)
  ..lineTo(20, 12)
  ..moveTo(4, 16.5)
  ..lineTo(15, 16.5)
  ..moveTo(19, 16.5)
  ..lineTo(20, 16.5)
  ..addOval(const Rect.fromLTWH(13, 5.5, 4, 4))
  ..addOval(const Rect.fromLTWH(7.5, 10, 4, 4))
  ..addOval(const Rect.fromLTWH(15, 14.5, 4, 4));

Path _lockStroke() => Path()
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(5.5, 10.5, 13, 9), const Radius.circular(2.2)))
  ..moveTo(8.5, 10.5)
  ..lineTo(8.5, 8)
  ..arcToPoint(const Offset(15.5, 8), radius: const Radius.elliptical(3.5, 3.5), rotation: 0, largeArc: false, clockwise: true)
  ..lineTo(15.5, 10.5);

Path _lockFill() => Path()
  ..addOval(const Rect.fromLTWH(10.7, 13.7, 2.6, 2.6));

Path _shieldStroke() => Path()
  ..moveTo(12, 3.5)
  ..lineTo(19, 6)
  ..lineTo(19, 11.5)
  ..cubicTo(19, 16.1, 16, 19.1, 12, 20.5)
  ..cubicTo(8, 19.1, 5, 16.1, 5, 11.5)
  ..lineTo(5, 6)
  ..lineTo(12, 3.5)
  ..close();

Path _shieldCheckStroke() => Path()
  ..moveTo(12, 3.5)
  ..lineTo(19, 6)
  ..lineTo(19, 11.5)
  ..cubicTo(19, 16.1, 16, 19.1, 12, 20.5)
  ..cubicTo(8, 19.1, 5, 16.1, 5, 11.5)
  ..lineTo(5, 6)
  ..lineTo(12, 3.5)
  ..close()
  ..moveTo(9, 11.8)
  ..lineTo(11.2, 14)
  ..lineTo(15.2, 9.4);

Path _keyStroke() => Path()
  ..addOval(const Rect.fromLTWH(4.2, 11.2, 7.6, 7.6))
  ..moveTo(10.8, 12.2)
  ..lineTo(19.5, 3.5)
  ..moveTo(15.5, 7.5)
  ..lineTo(18, 10)
  ..moveTo(12.8, 10.2)
  ..lineTo(15, 12.4);

Path _clockStroke() => Path()
  ..addOval(const Rect.fromLTWH(4.5, 4.5, 15, 15))
  ..moveTo(12, 7.5)
  ..lineTo(12, 12)
  ..lineTo(15, 14);

Path _historyStroke() => Path()
  ..moveTo(4.8, 12)
  ..arcToPoint(const Offset(6.9, 6.9), radius: const Radius.elliptical(7.2, 7.2), rotation: 0, largeArc: true, clockwise: false)
  ..moveTo(4.8, 6.9)
  ..lineTo(4.8, 10.3)
  ..lineTo(8.2, 10.3)
  ..moveTo(12, 8.7)
  ..lineTo(12, 12)
  ..lineTo(14.6, 13.6);

Path _qrStroke() => Path()
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(4, 4, 6, 6), const Radius.circular(1)))
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(14, 4, 6, 6), const Radius.circular(1)))
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(4, 14, 6, 6), const Radius.circular(1)));

Path _qrFill() => Path()
  ..addRect(const Rect.fromLTWH(6.4, 6.4, 1.2, 1.2))
  ..addRect(const Rect.fromLTWH(16.4, 6.4, 1.2, 1.2))
  ..addRect(const Rect.fromLTWH(6.4, 16.4, 1.2, 1.2))
  ..moveTo(14, 14)
  ..lineTo(16.5, 14)
  ..lineTo(16.5, 16.5)
  ..lineTo(14, 16.5)
  ..close()
  ..moveTo(17.5, 17.5)
  ..lineTo(20, 17.5)
  ..lineTo(20, 20)
  ..lineTo(17.5, 20)
  ..close();

Path _phoneStroke() => Path()
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(7, 3.5, 10, 17), const Radius.circular(2.2)))
  ..moveTo(10.8, 18)
  ..lineTo(13.2, 18);

Path _laptopStroke() => Path()
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(5, 5.5, 14, 9.5), const Radius.circular(1.6)))
  ..moveTo(3, 18.5)
  ..lineTo(21, 18.5);

Path _monitorStroke() => Path()
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(3.5, 5, 17, 11), const Radius.circular(1.8)))
  ..moveTo(12, 16)
  ..lineTo(12, 19.5)
  ..moveTo(8.5, 19.5)
  ..lineTo(15.5, 19.5);

Path _tabletStroke() => Path()
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(5.5, 3.5, 13, 17), const Radius.circular(2.2)))
  ..moveTo(10.8, 18)
  ..lineTo(13.2, 18);

Path _terminalStroke() => Path()
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(3.5, 4.5, 17, 15), const Radius.circular(2)))
  ..moveTo(7, 9.5)
  ..lineTo(10, 12)
  ..lineTo(7, 14.5)
  ..moveTo(12.5, 15)
  ..lineTo(17, 15);

Path _nodeStroke() => Path()
  ..moveTo(12, 3)
  ..lineTo(19.8, 7.5)
  ..lineTo(19.8, 16.5)
  ..lineTo(12, 21)
  ..lineTo(4.2, 16.5)
  ..lineTo(4.2, 7.5)
  ..lineTo(12, 3)
  ..close();

Path _nodeFill() => Path()
  ..addOval(const Rect.fromLTWH(10, 10, 4, 4));

Path _relayStroke() => Path()
  ..moveTo(12, 4)
  ..lineTo(20, 12)
  ..lineTo(12, 20)
  ..lineTo(4, 12)
  ..lineTo(12, 4)
  ..close()
  ..moveTo(8.5, 12)
  ..lineTo(14.5, 12)
  ..moveTo(12.2, 9.6)
  ..lineTo(14.6, 12)
  ..lineTo(12.2, 14.4);

Path _usersStroke() => Path()
  ..addOval(const Rect.fromLTWH(5.8, 5.8, 6.4, 6.4))
  ..moveTo(3.5, 19)
  ..cubicTo(4.1, 16, 6.3, 14.4, 9, 14.4)
  ..cubicTo(11.7, 14.4, 13.9, 16, 14.5, 19)
  ..addOval(const Rect.fromLTWH(14.2, 6.9, 5.2, 5.2))
  ..moveTo(16.4, 14.6)
  ..cubicTo(18.7, 14.8, 20.3, 16.3, 20.8, 18.8);

Path _userStroke() => Path()
  ..addOval(const Rect.fromLTWH(8.4, 4.9, 7.2, 7.2))
  ..moveTo(5, 20)
  ..cubicTo(5.8, 16.4, 8.6, 14.6, 12, 14.6)
  ..cubicTo(15.4, 14.6, 18.2, 16.4, 19, 20);

Path _sparkStroke() => Path()
  ..moveTo(12, 3.5)
  ..lineTo(12, 8.1)
  ..moveTo(12, 15.9)
  ..lineTo(12, 20.5)
  ..moveTo(3.5, 12)
  ..lineTo(8.1, 12)
  ..moveTo(15.9, 12)
  ..lineTo(20.5, 12)
  ..moveTo(6.2, 6.2)
  ..lineTo(9.2, 9.2)
  ..moveTo(14.8, 14.8)
  ..lineTo(17.8, 17.8)
  ..moveTo(17.8, 6.2)
  ..lineTo(14.8, 9.2)
  ..moveTo(9.2, 14.8)
  ..lineTo(6.2, 17.8);

Path _sparkFill() => Path()
  ..addOval(const Rect.fromLTWH(10.3, 10.3, 3.4, 3.4));

Path _gitStroke() => Path()
  ..addOval(const Rect.fromLTWH(3.6, 3.6, 4.8, 4.8))
  ..addOval(const Rect.fromLTWH(3.6, 15.6, 4.8, 4.8))
  ..addOval(const Rect.fromLTWH(15.6, 5.6, 4.8, 4.8))
  ..moveTo(6, 8.4)
  ..lineTo(6, 15.6)
  ..moveTo(18, 10.4)
  ..cubicTo(18, 14, 15, 15.2, 11.6, 15.2)
  ..lineTo(8.4, 15.2);

Path _archiveStroke() => Path()
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(3.5, 4.5, 17, 4.5), const Radius.circular(1.2)))
  ..moveTo(5.5, 9)
  ..lineTo(5.5, 18)
  ..cubicTo(5.5, 18.8, 6.2, 19.5, 7, 19.5)
  ..lineTo(17, 19.5)
  ..cubicTo(17.8, 19.5, 18.5, 18.8, 18.5, 18)
  ..lineTo(18.5, 9)
  ..moveTo(10, 12.5)
  ..lineTo(14, 12.5);

Path _databaseStroke() => Path()
  ..addOval(const Rect.fromLTWH(5, 3.2, 14, 5.6))
  ..moveTo(5, 6)
  ..lineTo(5, 18)
  ..cubicTo(5, 19.5, 8.1, 20.8, 12, 20.8)
  ..cubicTo(15.9, 20.8, 19, 19.5, 19, 18)
  ..lineTo(19, 6)
  ..moveTo(5, 12)
  ..cubicTo(5, 13.5, 8.1, 14.8, 12, 14.8)
  ..cubicTo(15.9, 14.8, 19, 13.5, 19, 12);

Path _trashStroke() => Path()
  ..moveTo(5, 7)
  ..lineTo(19, 7)
  ..moveTo(9.5, 7)
  ..lineTo(9.5, 5.2)
  ..cubicTo(9.5, 4.5, 10, 4, 10.7, 4)
  ..lineTo(13.3, 4)
  ..cubicTo(14, 4, 14.5, 4.5, 14.5, 5.2)
  ..lineTo(14.5, 7)
  ..moveTo(7, 7)
  ..lineTo(7.8, 19)
  ..cubicTo(7.85, 19.8, 8.5, 20.5, 9.3, 20.5)
  ..lineTo(14.7, 20.5)
  ..cubicTo(15.5, 20.5, 16.15, 19.8, 16.2, 19)
  ..lineTo(17, 7)
  ..moveTo(10.2, 10.5)
  ..lineTo(10.2, 16.5)
  ..moveTo(13.8, 10.5)
  ..lineTo(13.8, 16.5);

Path _eyeStroke() => Path()
  ..moveTo(2.5, 12)
  ..cubicTo(2.5, 12, 6, 5.8, 12, 5.8)
  ..cubicTo(18, 5.8, 21.5, 12, 21.5, 12)
  ..cubicTo(21.5, 12, 18, 18.2, 12, 18.2)
  ..cubicTo(6, 18.2, 2.5, 12, 2.5, 12)
  ..close()
  ..addOval(const Rect.fromLTWH(9.4, 9.4, 5.2, 5.2));

Path _eyeOffStroke() => Path()
  ..moveTo(2.5, 12)
  ..cubicTo(2.5, 12, 6, 5.8, 12, 5.8)
  ..cubicTo(13.6, 5.8, 15, 6.2, 16.3, 6.8)
  ..moveTo(21.5, 12)
  ..cubicTo(21.5, 12, 18, 18.2, 12, 18.2)
  ..cubicTo(10.4, 18.2, 9, 17.8, 7.7, 17.2)
  ..moveTo(4, 20)
  ..lineTo(20, 4);

Path _pencilStroke() => Path()
  ..moveTo(4, 20)
  ..lineTo(5, 16)
  ..lineTo(16.5, 4.5)
  ..arcToPoint(const Offset(19.5, 7.5), radius: const Radius.elliptical(2.1, 2.1), rotation: 0, largeArc: false, clockwise: true)
  ..lineTo(8, 19)
  ..lineTo(4, 20)
  ..close()
  ..moveTo(13.5, 7.5)
  ..lineTo(16.5, 10.5);

Path _flagStroke() => Path()
  ..moveTo(5.5, 21)
  ..lineTo(5.5, 4)
  ..moveTo(5.5, 4.5)
  ..cubicTo(9.5, 2.5, 12.5, 6.5, 18, 4.8)
  ..lineTo(18, 13)
  ..cubicTo(12.5, 14.7, 9.5, 10.7, 5.5, 12.7);

Path _scaleStroke() => Path()
  ..moveTo(12, 4)
  ..lineTo(12, 20)
  ..moveTo(8, 20)
  ..lineTo(16, 20)
  ..moveTo(12, 6)
  ..lineTo(6.5, 7.5)
  ..moveTo(12, 6)
  ..lineTo(17.5, 7.5)
  ..moveTo(6.5, 7.5)
  ..lineTo(3.8, 13)
  ..arcToPoint(const Offset(9.2, 13), radius: const Radius.elliptical(2.9, 2.9), rotation: 0, largeArc: false, clockwise: false)
  ..lineTo(6.5, 7.5)
  ..close()
  ..moveTo(17.5, 7.5)
  ..lineTo(14.8, 13)
  ..arcToPoint(const Offset(20.2, 13), radius: const Radius.elliptical(2.9, 2.9), rotation: 0, largeArc: false, clockwise: false)
  ..lineTo(17.5, 7.5)
  ..close();

Path _bookStroke() => Path()
  ..moveTo(5, 4.5)
  ..lineTo(16.5, 4.5)
  ..cubicTo(17.6, 4.5, 18.5, 5.4, 18.5, 6.5)
  ..lineTo(18.5, 19.5)
  ..lineTo(7, 19.5)
  ..cubicTo(5.9, 19.5, 5, 18.6, 5, 17.5)
  ..lineTo(5, 4.5)
  ..close()
  ..moveTo(5, 17.5)
  ..cubicTo(5, 16.4, 5.9, 15.5, 7, 15.5)
  ..lineTo(18.5, 15.5)
  ..moveTo(9, 8.5)
  ..lineTo(15, 8.5);

Path _sunStroke() => Path()
  ..addOval(const Rect.fromLTWH(8.4, 8.4, 7.2, 7.2))
  ..moveTo(12, 3)
  ..lineTo(12, 5)
  ..moveTo(12, 19)
  ..lineTo(12, 21)
  ..moveTo(3, 12)
  ..lineTo(5, 12)
  ..moveTo(19, 12)
  ..lineTo(21, 12)
  ..moveTo(5.4, 5.4)
  ..lineTo(6.8, 6.8)
  ..moveTo(17.2, 17.2)
  ..lineTo(18.6, 18.6)
  ..moveTo(18.6, 5.4)
  ..lineTo(17.2, 6.8)
  ..moveTo(6.8, 17.2)
  ..lineTo(5.4, 18.6);

Path _bellStroke() => Path()
  ..moveTo(6, 16)
  ..lineTo(6, 10.5)
  ..arcToPoint(const Offset(18, 10.5), radius: const Radius.elliptical(6, 6), rotation: 0, largeArc: false, clockwise: true)
  ..lineTo(18, 16)
  ..lineTo(19.8, 18.5)
  ..lineTo(4.2, 18.5)
  ..lineTo(6, 16)
  ..close()
  ..moveTo(10, 21)
  ..lineTo(14, 21);

Path _searchStroke() => Path()
  ..addOval(const Rect.fromLTWH(4.5, 4.5, 13, 13))
  ..moveTo(15.8, 15.8)
  ..lineTo(20, 20);

Path _plusStroke() => Path()
  ..moveTo(12, 5)
  ..lineTo(12, 19)
  ..moveTo(5, 12)
  ..lineTo(19, 12);

Path _minusStroke() => Path()
  ..moveTo(5, 12)
  ..lineTo(19, 12);

Path _sendStroke() => Path()
  ..moveTo(20, 4)
  ..lineTo(4.3, 10.8)
  ..lineTo(10.3, 13.2)
  ..lineTo(12.7, 19.2)
  ..lineTo(20, 4)
  ..close()
  ..moveTo(10.3, 13.2)
  ..lineTo(20, 4);

Path _clipStroke() => Path()
  ..moveTo(8.5, 12.5)
  ..lineTo(15.3, 5.7)
  ..arcToPoint(const Offset(20.1, 10.5), radius: const Radius.elliptical(3.4, 3.4), rotation: 0, largeArc: false, clockwise: true)
  ..lineTo(11.8, 18.8)
  ..arcToPoint(const Offset(4.4, 11.4), radius: const Radius.elliptical(5.2, 5.2), rotation: 0, largeArc: false, clockwise: true)
  ..lineTo(12.4, 3.4);

Path _imageStroke() => Path()
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(3.5, 5, 17, 14), const Radius.circular(2)))
  ..addOval(const Rect.fromLTWH(7.3, 8.3, 3.4, 3.4))
  ..moveTo(4.5, 17.5)
  ..lineTo(10, 12)
  ..lineTo(14, 16)
  ..lineTo(16.5, 13.5)
  ..lineTo(19.5, 17);

Path _stickerStroke() => Path()
  ..moveTo(5, 4.5)
  ..lineTo(19, 4.5)
  ..cubicTo(19.3, 4.5, 19.5, 4.7, 19.5, 5)
  ..lineTo(19.5, 14)
  ..lineTo(13.5, 20)
  ..lineTo(5, 20)
  ..cubicTo(4.7, 20, 4.5, 19.8, 4.5, 19.5)
  ..lineTo(4.5, 5)
  ..cubicTo(4.5, 4.7, 4.7, 4.5, 5, 4.5)
  ..close()
  ..moveTo(13.5, 19.5)
  ..lineTo(13.5, 14)
  ..lineTo(19.5, 14)
  ..moveTo(8.7, 9.7)
  ..lineTo(8.71, 9.7)
  ..moveTo(14.3, 9.7)
  ..lineTo(14.31, 9.7)
  ..moveTo(8.8, 12.4)
  ..cubicTo(9.6, 13.3, 10.7, 13.7, 12, 13.7);

Path _replyStroke() => Path()
  ..moveTo(9.5, 7)
  ..lineTo(4, 12)
  ..lineTo(9.5, 17)
  ..moveTo(4.5, 12)
  ..lineTo(14, 12)
  ..cubicTo(17.6, 12, 20, 14.4, 20, 18);

Path _threadStroke() => Path()
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(3.5, 4, 12.5, 9.5), const Radius.circular(2.5)))
  ..moveTo(8.5, 16.5)
  ..lineTo(16, 16.5)
  ..cubicTo(18, 16.5, 19.5, 15, 19.5, 13)
  ..lineTo(19.5, 8.5)
  ..moveTo(8.5, 13.5)
  ..lineTo(8.5, 19)
  ..lineTo(11.5, 16.5);

Path _moreStroke() => Path();

Path _moreFill() => Path()
  ..addOval(const Rect.fromLTWH(4.1, 10.6, 2.8, 2.8))
  ..addOval(const Rect.fromLTWH(10.6, 10.6, 2.8, 2.8))
  ..addOval(const Rect.fromLTWH(17.1, 10.6, 2.8, 2.8));

Path _xStroke() => Path()
  ..moveTo(6, 6)
  ..lineTo(18, 18)
  ..moveTo(18, 6)
  ..lineTo(6, 18);

Path _checkStroke() => Path()
  ..moveTo(4.5, 12.5)
  ..lineTo(9.5, 17.5)
  ..lineTo(19.5, 7);

Path _chevRStroke() => Path()
  ..moveTo(9.5, 5.5)
  ..lineTo(16, 12)
  ..lineTo(9.5, 18.5);

Path _chevDStroke() => Path()
  ..moveTo(5.5, 9.5)
  ..lineTo(12, 16)
  ..lineTo(18.5, 9.5);

Path _chevLStroke() => Path()
  ..moveTo(14.5, 5.5)
  ..lineTo(8, 12)
  ..lineTo(14.5, 18.5);

Path _arrowRStroke() => Path()
  ..moveTo(4, 12)
  ..lineTo(19, 12)
  ..moveTo(13.5, 6.5)
  ..lineTo(19, 12)
  ..lineTo(13.5, 17.5);

Path _refreshStroke() => Path()
  ..moveTo(19.5, 12)
  ..arcToPoint(const Offset(17.3, 6.7), radius: const Radius.elliptical(7.5, 7.5), rotation: 0, largeArc: true, clockwise: true)
  ..moveTo(19.5, 4.5)
  ..lineTo(19.5, 8.3)
  ..lineTo(15.7, 8.3);

Path _downloadStroke() => Path()
  ..moveTo(12, 4)
  ..lineTo(12, 15)
  ..moveTo(6.5, 10.5)
  ..lineTo(12, 16)
  ..lineTo(17.5, 10.5)
  ..moveTo(4.5, 19.5)
  ..lineTo(19.5, 19.5);

Path _copyStroke() => Path()
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(8.5, 8.5, 11, 11), const Radius.circular(2)))
  ..moveTo(5.5, 15.5)
  ..lineTo(4.5, 15.5)
  ..cubicTo(3.7, 15.5, 3, 14.8, 3, 14)
  ..lineTo(3, 5)
  ..cubicTo(3, 4.2, 3.7, 3.5, 4.5, 3.5)
  ..lineTo(13.5, 3.5)
  ..cubicTo(14.3, 3.5, 15, 4.2, 15, 5)
  ..lineTo(15, 6);

Path _expandStroke() => Path()
  ..moveTo(9, 4.5)
  ..lineTo(4.5, 4.5)
  ..lineTo(4.5, 9)
  ..moveTo(15, 4.5)
  ..lineTo(19.5, 4.5)
  ..lineTo(19.5, 9)
  ..moveTo(9, 19.5)
  ..lineTo(4.5, 19.5)
  ..lineTo(4.5, 15)
  ..moveTo(15, 19.5)
  ..lineTo(19.5, 19.5)
  ..lineTo(19.5, 15);

Path _moonStroke() => Path()
  ..moveTo(20, 14.5)
  ..arcToPoint(const Offset(9.5, 4), radius: const Radius.elliptical(8.5, 8.5), rotation: 0, largeArc: true, clockwise: true)
  ..arcToPoint(const Offset(20, 14.5), radius: const Radius.elliptical(7, 7), rotation: 0, largeArc: false, clockwise: false)
  ..close();

Path _wifiStroke() => Path()
  ..moveTo(2.5, 9.5)
  ..cubicTo(5, 7, 8.3, 5.5, 12, 5.5)
  ..cubicTo(15.7, 5.5, 19, 7, 21.5, 9.5)
  ..moveTo(5.5, 13)
  ..cubicTo(7.3, 11.3, 9.5, 10.3, 12, 10.3)
  ..cubicTo(14.5, 10.3, 16.7, 11.3, 18.5, 13)
  ..moveTo(8.7, 16.4)
  ..cubicTo(9.6, 15.6, 10.7, 15.1, 12, 15.1)
  ..cubicTo(13.3, 15.1, 14.4, 15.6, 15.3, 16.4);

Path _wifiFill() => Path()
  ..addOval(const Rect.fromLTWH(10.8, 18, 2.4, 2.4));

Path _envelopeStroke() => Path()
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(3, 5.5, 18, 13), const Radius.circular(2)))
  ..moveTo(3.5, 7)
  ..lineTo(12, 13)
  ..lineTo(20.5, 7);

Path _linkStroke() => Path()
  ..moveTo(9.5, 14.5)
  ..lineTo(14.5, 9.5)
  ..moveTo(8, 11)
  ..lineTo(5.2, 13.8)
  ..arcToPoint(const Offset(10.2, 18.8), radius: const Radius.elliptical(3.5, 3.5), rotation: 0, largeArc: false, clockwise: false)
  ..lineTo(13, 16)
  ..moveTo(11, 8)
  ..lineTo(13.8, 5.2)
  ..arcToPoint(const Offset(18.8, 10.2), radius: const Radius.elliptical(3.5, 3.5), rotation: 0, largeArc: false, clockwise: true)
  ..lineTo(16, 13);

Path _fingerprintStroke() => Path()
  ..moveTo(8, 5.6)
  ..arcToPoint(const Offset(21, 12), radius: const Radius.elliptical(9, 9), rotation: 0, largeArc: false, clockwise: true)
  ..cubicTo(21, 13.6, 20.8, 15.2, 20.4, 16.7)
  ..moveTo(5.5, 14)
  ..arcToPoint(const Offset(8.4, 8.4), radius: const Radius.elliptical(6.5, 6.5), rotation: 0, largeArc: false, clockwise: true)
  ..moveTo(12, 11)
  ..arcToPoint(const Offset(15, 14), radius: const Radius.elliptical(3, 3), rotation: 0, largeArc: false, clockwise: true)
  ..cubicTo(15, 16, 14.5, 18, 13.5, 19.5)
  ..moveTo(9, 14)
  ..cubicTo(9, 16, 8.6, 17.6, 7.8, 19)
  ..moveTo(12, 7.5)
  ..arcToPoint(const Offset(18.5, 14), radius: const Radius.elliptical(6.5, 6.5), rotation: 0, largeArc: false, clockwise: true)
  ..cubicTo(18.5, 15.6, 18.3, 17.2, 17.8, 18.7);

Path _zapStroke() => Path()
  ..moveTo(13, 3)
  ..lineTo(5, 13.5)
  ..lineTo(10, 13.5)
  ..lineTo(10.5, 21)
  ..lineTo(18.5, 10.5)
  ..lineTo(13.5, 10.5)
  ..lineTo(13, 3)
  ..close();

Path _fileStroke() => Path()
  ..moveTo(6, 3.5)
  ..lineTo(14, 3.5)
  ..lineTo(18, 7.5)
  ..lineTo(18, 20)
  ..cubicTo(18, 20.3, 17.8, 20.5, 17.5, 20.5)
  ..lineTo(6.5, 20.5)
  ..cubicTo(6.2, 20.5, 6, 20.3, 6, 20)
  ..lineTo(6, 4)
  ..cubicTo(6, 3.7, 6.2, 3.5, 6.5, 3.5)
  ..close()
  ..moveTo(14, 3.5)
  ..lineTo(14, 8)
  ..lineTo(18, 8)
  ..moveTo(9, 12)
  ..lineTo(15, 12)
  ..moveTo(9, 15.5)
  ..lineTo(15, 15.5);

Path _boxStroke() => Path()
  ..moveTo(12, 3)
  ..lineTo(20, 7)
  ..lineTo(20, 17)
  ..lineTo(12, 21)
  ..lineTo(4, 17)
  ..lineTo(4, 7)
  ..lineTo(12, 3)
  ..close()
  ..moveTo(4.3, 7.2)
  ..lineTo(12, 11)
  ..lineTo(19.7, 7.2)
  ..moveTo(12, 11)
  ..lineTo(12, 20.5);

Path _routeStroke() => Path()
  ..addOval(const Rect.fromLTWH(3.3, 15.8, 4.4, 4.4))
  ..addOval(const Rect.fromLTWH(16.3, 3.8, 4.4, 4.4))
  ..moveTo(7.7, 18)
  ..lineTo(15, 18)
  ..arcToPoint(const Offset(15, 11), radius: const Radius.elliptical(3.5, 3.5), rotation: 0, largeArc: false, clockwise: false)
  ..lineTo(9, 11)
  ..arcToPoint(const Offset(9, 4), radius: const Radius.elliptical(3.5, 3.5), rotation: 0, largeArc: false, clockwise: true)
  ..lineTo(16.3, 4);

Path _gaugeStroke() => Path()
  ..moveTo(12, 4.5)
  ..arcToPoint(const Offset(20.5, 13), radius: const Radius.elliptical(8.5, 8.5), rotation: 0, largeArc: false, clockwise: true)
  ..cubicTo(20.5, 15.3, 19.6, 17.4, 18.1, 19)
  ..lineTo(5.9, 19)
  ..arcToPoint(const Offset(3.5, 13), radius: const Radius.elliptical(8.46, 8.46), rotation: 0, largeArc: false, clockwise: true)
  ..arcToPoint(const Offset(12, 4.5), radius: const Radius.elliptical(8.5, 8.5), rotation: 0, largeArc: false, clockwise: true)
  ..close()
  ..moveTo(12, 13)
  ..lineTo(15.5, 9.5);

Path _gaugeFill() => Path()
  ..addOval(const Rect.fromLTWH(10.7, 11.7, 2.6, 2.6));

Path _compassStroke() => Path()
  ..addOval(const Rect.fromLTWH(4, 4, 16, 16))
  ..moveTo(14.8, 9.2)
  ..lineTo(13, 13.8)
  ..lineTo(8.4, 15.6)
  ..lineTo(10.2, 11)
  ..lineTo(14.8, 9.2)
  ..close();

Path _flaskStroke() => Path()
  ..moveTo(9.5, 3.5)
  ..lineTo(14.5, 3.5)
  ..moveTo(10.5, 3.5)
  ..lineTo(10.5, 8.5)
  ..lineTo(5, 18.5)
  ..cubicTo(4.4, 19.6, 5.2, 20.5, 6.3, 20.5)
  ..lineTo(17.7, 20.5)
  ..cubicTo(18.8, 20.5, 19.6, 19.6, 19, 18.5)
  ..lineTo(13.5, 8.5)
  ..lineTo(13.5, 3.5)
  ..moveTo(7.5, 15)
  ..lineTo(16.5, 15);

Path _codeStroke() => Path()
  ..moveTo(8.5, 8)
  ..lineTo(4.5, 12)
  ..lineTo(8.5, 16)
  ..moveTo(15.5, 8)
  ..lineTo(19.5, 12)
  ..lineTo(15.5, 16);

Path _atStroke() => Path()
  ..addOval(const Rect.fromLTWH(8.8, 8.8, 6.4, 6.4))
  ..moveTo(15.2, 12)
  ..lineTo(15.2, 13.3)
  ..arcToPoint(const Offset(19.8, 13.3), radius: const Radius.elliptical(2.3, 2.3), rotation: 0, largeArc: false, clockwise: false)
  ..lineTo(19.8, 12)
  ..arcToPoint(const Offset(16.8, 18.2), radius: const Radius.elliptical(7.8, 7.8), rotation: 0, largeArc: true, clockwise: false);

Path _externalStroke() => Path()
  ..moveTo(9, 5)
  ..lineTo(5.5, 5)
  ..cubicTo(4.7, 5, 4, 5.7, 4, 6.5)
  ..lineTo(4, 18.5)
  ..cubicTo(4, 19.3, 4.7, 20, 5.5, 20)
  ..lineTo(17.5, 20)
  ..cubicTo(18.3, 20, 19, 19.3, 19, 18.5)
  ..lineTo(19, 15)
  ..moveTo(14, 4)
  ..lineTo(20, 4)
  ..lineTo(20, 10)
  ..moveTo(20, 4)
  ..lineTo(11, 13);

Path _infoStroke() => Path()
  ..addOval(const Rect.fromLTWH(4, 4, 16, 16))
  ..moveTo(12, 11)
  ..lineTo(12, 16)
  ..moveTo(12, 7.8)
  ..lineTo(12.01, 7.8);

Path _batteryStroke() => Path()
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(2.5, 8, 17, 8), const Radius.circular(2)))
  ..moveTo(21.5, 10.5)
  ..lineTo(21.5, 13.5);

Path _batteryFill() => Path()
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(4.5, 10, 10, 4), const Radius.circular(1)));

Path _hubdStroke() => Path()
  ..moveTo(6, 18)
  ..lineTo(10.5, 18)
  ..cubicTo(11.9, 18, 13, 16.9, 13, 15.5)
  ..lineTo(13, 8.5)
  ..cubicTo(13, 7.1, 14.1, 6, 15.5, 6)
  ..lineTo(18, 6)
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(3.4, 15.4, 5.2, 5.2), const Radius.circular(1.6)))
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(10.4, 9.4, 5.2, 5.2), const Radius.circular(1.6)))
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(15.4, 3.4, 5.2, 5.2), const Radius.circular(1.6)));

Path _hubdFill() => Path()
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(3.4, 15.4, 5.2, 5.2), const Radius.circular(1.6)))
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(10.4, 9.4, 5.2, 5.2), const Radius.circular(1.6)))
  ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(15.4, 3.4, 5.2, 5.2), const Radius.circular(1.6)));
