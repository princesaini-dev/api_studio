/// The one place that imports Flutter's Material and Cupertino widgets.
///
/// Flutter 3.47 deprecated these libraries in favour of `material_ui` and
/// `cupertino_ui`, which need Flutter 3.47 or newer. API Studio supports
/// Flutter 3.27 and up, so it keeps using the built-in ones for now. When
/// the minimum Flutter version reaches 3.47, change the exports here.
library;

// ignore: deprecated_member_use
export 'package:flutter/cupertino.dart' show CupertinoButton;
// ignore: deprecated_member_use
export 'package:flutter/material.dart';
