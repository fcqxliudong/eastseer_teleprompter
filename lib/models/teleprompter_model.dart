import 'package:flutter/material.dart';

enum PlayMode {
  manual,
  voiceControlled,
}

class TeleprompterModel {
  String text;
  double scrollSpeed;
  double fontSize;
  bool isPlaying;
  bool isMirrored;
  Color textColor;
  Color backgroundColor;
  PlayMode playMode;

  TeleprompterModel({
    this.text = '',
    this.scrollSpeed = 1.0,
    this.fontSize = 48.0,
    this.isPlaying = false,
    this.isMirrored = false,
    this.textColor = Colors.white,
    this.backgroundColor = Colors.black,
    this.playMode = PlayMode.voiceControlled,
  });

  TeleprompterModel copyWith({
    String? text,
    double? scrollSpeed,
    double? fontSize,
    bool? isPlaying,
    bool? isMirrored,
    Color? textColor,
    Color? backgroundColor,
    PlayMode? playMode,
  }) {
    return TeleprompterModel(
      text: text ?? this.text,
      scrollSpeed: scrollSpeed ?? this.scrollSpeed,
      fontSize: fontSize ?? this.fontSize,
      isPlaying: isPlaying ?? this.isPlaying,
      isMirrored: isMirrored ?? this.isMirrored,
      textColor: textColor ?? this.textColor,
      backgroundColor: backgroundColor ?? this.backgroundColor,
      playMode: playMode ?? this.playMode,
    );
  }
}
