String normalSymbol(String raw) => watchSymbol(raw) ?? raw.trim().toUpperCase();

String? watchSymbol(String raw) {
  final value = raw.trim().toUpperCase();
  if (const {
    'SH000001',
    'SH000300',
    'SH000688',
    'SZ399001',
    'SZ399006',
    'SZ399107'
  }.contains(value)) {
    return value.toLowerCase();
  }
  final mainland = RegExp(
          r'^(?:(SH|SZ|BJ))?([036489][0-9]{5}|(?:15|16|51|56|58)[0-9]{4})(?:\.(SH|SS|SZ|BJ))?$')
      .firstMatch(value);
  if (mainland != null) {
    final code = mainland[2]!;
    final String exchange;
    if (code.startsWith('5') ||
        code.startsWith('6') ||
        code.startsWith('9') && !code.startsWith('92')) {
      exchange = 'SH';
    } else if ('489'.contains(code[0])) {
      exchange = 'BJ';
    } else {
      exchange = 'SZ';
    }
    for (final provided in [mainland[1], mainland[3]]) {
      if (provided != null &&
          (provided == 'SS' ? 'SH' : provided) != exchange) {
        return null;
      }
    }
    return '${exchange.toLowerCase()}$code';
  }
  if (RegExp(r'^[0-9]{1,5}\.HK$').hasMatch(value)) {
    return '${value.split('.').first.padLeft(4, '0')}.HK';
  }
  if (RegExp(r'^[A-Z][A-Z0-9-]{0,9}$').hasMatch(value)) return value;
  return null;
}
