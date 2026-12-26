import 'dart:convert';
import 'dart:io';

import 'package:benchmark/megasprite/baseline_page.dart';
import 'package:flutter/material.dart';

void main() {
  runApp(
    MaterialApp(
      theme: ThemeData.dark(),
      debugShowCheckedModeBanner: false,
      home: BaselinePage(
        onProgress: (message) => stdout.writeln('MEGASPRITE_PROGRESS $message'),
        onError: (error) {
          stderr.writeln(error);
          exit(1);
        },
        onComplete: (report) async {
          stdout.writeln('MEGASPRITE_JSON ${jsonEncode(report)}');
          await stdout.flush();
          exit(0);
        },
      ),
    ),
  );
}
