import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/read_aloud_character_silhouette.dart';
import 'package:fqapp/services/read_aloud_character_art.dart';

void main() {
  test('四类男女主配角和中性剪影独立绘制，未标注身份时统一回退', () async {
    final sheet = ui.PictureRecorder();
    final canvas = ui.Canvas(sheet);
    final hashes = <Digest>{};
    var index = 0;
    Future<Digest> render(
      CharacterSilhouetteStyle style,
      CharacterArtGender gender,
      CharacterArtRole role, {
      bool eink = false,
      bool avatar = false,
    }) async {
      final painter = CharacterSilhouettePainter(
        gender: gender,
        role: role,
        style: style,
        eink: eink,
        avatar: avatar,
      );
      final size = ui.Size(160, avatar ? 160 : 240);
      final recorder = ui.PictureRecorder();
      painter.paint(ui.Canvas(recorder), size);
      final picture = recorder.endRecording();
      final image = await picture.toImage(160, size.height.toInt());
      final bytes = (await image.toByteData())!.buffer.asUint8List();
      if (eink) {
        for (var i = 0; i < bytes.length; i += 4) {
          if (bytes[i] != bytes[i + 1] || bytes[i] != bytes[i + 2]) {
            fail('彩色像素出现在墨水屏');
          }
        }
      } else if (!avatar && index < 17) {
        canvas.drawImage(
          image,
          ui.Offset(index % 4 * 160.0, index ~/ 4 * 240.0),
          ui.Paint(),
        );
        index++;
      }
      image.dispose();
      picture.dispose();
      return sha256.convert(bytes);
    }

    for (final style in CharacterSilhouetteStyle.values.skip(1)) {
      for (final role in CharacterArtRole.values.skip(1)) {
        for (final gender in CharacterArtGender.values.skip(1)) {
          hashes.add(await render(style, gender, role));
          await render(style, gender, role, eink: true, avatar: true);
        }
      }
    }
    final neutral = await render(
      CharacterSilhouetteStyle.generic,
      CharacterArtGender.unknown,
      CharacterArtRole.neutral,
    );
    expect(hashes..add(neutral), hasLength(17));
    expect(
      await render(
        CharacterSilhouetteStyle.fantasy,
        CharacterArtGender.male,
        CharacterArtRole.neutral,
      ),
      neutral,
    );
    expect(
      await render(
        CharacterSilhouetteStyle.modern,
        CharacterArtGender.unknown,
        CharacterArtRole.lead,
      ),
      neutral,
    );
    final picture = sheet.endRecording();
    const output = String.fromEnvironment('AUDIO_READ_ALOUD_CAPTURE_DIR');
    if (output.isNotEmpty) {
      final image = await picture.toImage(640, 1200);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(output).create(recursive: true);
      await File(
        '$output/silhouettes.png',
      ).writeAsBytes(png!.buffer.asUint8List());
      image.dispose();
    }
    picture.dispose();
  });
}
