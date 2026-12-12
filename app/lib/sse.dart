/// Parser incremental de Server-Sent Events.
class SseEvent {
  SseEvent(this.event, this.data);
  final String? event;
  final String data;
}

class SseParser {
  final StringBuffer _buffer = StringBuffer();

  List<SseEvent> push(String chunk) {
    _buffer.write(chunk.replaceAll('\r\n', '\n'));
    var text = _buffer.toString();
    final events = <SseEvent>[];
    var idx = text.indexOf('\n\n');
    while (idx >= 0) {
      final raw = text.substring(0, idx);
      text = text.substring(idx + 2);
      String? event;
      final data = <String>[];
      for (final line in raw.split('\n')) {
        if (line.startsWith('event:')) {
          event = line.substring(6).trim();
        } else if (line.startsWith('data:')) {
          final v = line.substring(5);
          data.add(v.startsWith(' ') ? v.substring(1) : v);
        }
      }
      if (event != null || data.isNotEmpty) {
        events.add(SseEvent(event, data.join('\n')));
      }
      idx = text.indexOf('\n\n');
    }
    _buffer
      ..clear()
      ..write(text);
    return events;
  }
}
