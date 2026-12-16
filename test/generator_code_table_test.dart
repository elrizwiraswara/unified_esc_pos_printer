import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:unified_esc_pos_printer/unified_esc_pos_printer.dart';

/// Printable payload of a single-line [bytes]: everything between the last
/// style command (underline, ESC - n) and the trailing line feed.
List<int> payload(List<int> bytes) {
  int start = 0;
  for (int i = 0; i < bytes.length - 2; i++) {
    if (bytes[i] == 0x1B && bytes[i + 1] == 0x2D) start = i + 3;
  }
  return bytes.sublist(start, bytes.length - 1);
}

/// Whether [bytes] contains [sequence] as a contiguous run.
bool containsRun(List<int> bytes, List<int> sequence) {
  for (int i = 0; i <= bytes.length - sequence.length; i++) {
    int j = 0;
    while (j < sequence.length && bytes[i + j] == sequence[j]) {
      j++;
    }
    if (j == sequence.length) return true;
  }
  return false;
}

void main() {
  late CapabilityProfile profile;
  late Generator gen;

  setUpAll(() async {
    profile = await CapabilityProfile.load(
      jsonString: '{"profiles":{"default":{"vendor":"Generic","name":"Generic",'
          '"description":"Generic","codePages":{"0":"CP437","2":"CP850",'
          '"16":"WPC1252","17":"CP866","18":"CP852","19":"CP858",'
          '"20":"Katakana","40":"ISO_8859-15","71":"CP1252"}}}}',
    );
  });

  setUp(() => gen = Generator(PaperSize.mm80, profile));

  test('text follows the global code table', () {
    expect(gen.setGlobalCodeTable('CP850'), [0x1B, 0x74, 2]);
    expect(payload(gen.text('é ñ')), [0x82, 0x20, 0xA4]);
  });

  test('text follows the code table of its style', () {
    const style = PrintTextStyle(codeTable: 'CP1252');
    expect(
      payload(gen.text('Café coûté 12,50 €', style: style)),
      [
        ...ascii.encode('Caf'), 0xE9, //
        ...ascii.encode(' co'), 0xFB, 0x74, 0xE9,
        ...ascii.encode(' 12,50 '), 0x80,
      ],
    );
  });

  test('the same text is encoded differently per code table', () {
    List<int> encode(String text, String table) =>
        payload(gen.text(text, style: PrintTextStyle(codeTable: table)));

    expect(encode('é', 'CP437'), [0x82]);
    expect(encode('é', 'WPC1252'), [0xE9]);
    expect(encode('šđ', 'CP852'), [0xE7, 0xD0]);
    expect(encode('Привет', 'CP866'), [0x8F, 0xE0, 0xA8, 0xA2, 0xA5, 0xE2]);
    expect(encode('€', 'CP858'), [0xD5]);
    expect(encode('€', 'ISO_8859-15'), [0xA4]);
  });

  test('a style code table stays active, as it does on the printer', () {
    gen.setGlobalCodeTable('CP1252');
    gen.text('é', style: const PrintTextStyle(codeTable: 'CP850'));
    expect(payload(gen.text('é')), [0x82]);
  });

  test('characters missing from the code table print as "?"', () {
    gen.setGlobalCodeTable('CP850');
    expect(payload(gen.text('é 5€ 😀')), [0x82, 0x20, 0x35, 0x3F, 0x20, 0x3F]);
  });

  test('row columns follow the global and per-column code tables', () {
    gen.setGlobalCodeTable('CP850');
    final bytes = gen.row([
      PrintColumn(text: 'Piña', flex: 1),
      PrintColumn(
        text: '5 €',
        flex: 1,
        style: const PrintTextStyle(codeTable: 'CP858'),
      ),
    ]);

    expect(containsRun(bytes, [0x50, 0x69, 0xA4, 0x61]), isTrue);
    expect(containsRun(bytes, [0x35, 0x20, 0xD5]), isTrue);
  });

  test('without a code table text is still encoded as Latin-1', () {
    expect(payload(gen.text('é ñ')), [0xE9, 0x20, 0xF1]);
  });

  test('reset() goes back to the default encoding', () {
    gen.setGlobalCodeTable('CP850');
    expect(gen.reset(), [0x1B, 0x40]);
    expect(payload(gen.text('é')), [0xE9]);
  });

  test('Ticket.clear() forgets the discarded code table', () {
    final ticket = Ticket(PaperSize.mm80, profile);
    ticket.setGlobalCodeTable('CP850');
    ticket.clear();
    expect(ticket.bytes, isEmpty);

    ticket.text('é');
    expect(payload(ticket.bytes), [0xE9]);
  });

  test('a custom codec takes precedence over the code table', () {
    final custom = Generator(PaperSize.mm80, profile, codec: utf8);
    custom.setGlobalCodeTable('CP850');
    expect(payload(custom.text('é')), [0xC3, 0xA9]);
  });

  test('textEncoded bytes are sent untouched', () {
    gen.setGlobalCodeTable('CP850');
    final bytes = Uint8List.fromList([0xE9, 0xF1]);
    expect(payload(gen.textEncoded(bytes)), [0xE9, 0xF1]);
  });

  test('a code table without a known mapping keeps using the codec', () {
    gen.setGlobalCodeTable('Katakana');
    expect(payload(gen.text('é')), [0xE9]);
  });

  test('an undefined code table throws and leaves the encoding unchanged', () {
    gen.setGlobalCodeTable('CP850');
    expect(() => gen.setGlobalCodeTable('CP999'), throwsArgumentError);
    expect(payload(gen.text('é')), [0x82]);
  });
}
