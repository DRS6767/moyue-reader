// 在已登录的 Edge 会话里打开章节页，读取渲染后的正文 DOM。
// dart run tool/cwm_edge_read.dart [chapterId]
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

Future<void> main(List<String> args) async {
  final cid = args.isNotEmpty ? args[0] : '107297359';
  final tabs = jsonDecode(
    await http.read(Uri.parse('http://127.0.0.1:9222/json/list')),
  ) as List;
  final tab = tabs.firstWhere(
    (t) => '${t['url']}'.contains('ciweimao'),
    orElse: () => throw 'Edge 里没找到刺猬猫页面',
  );
  final ws = await WebSocket.connect('${tab['webSocketDebuggerUrl']}');

  int id = 0;
  Future<Map<String, dynamic>> eval(String expr) async {
    final myId = ++id;
    ws.add(jsonEncode({
      'id': myId,
      'method': 'Runtime.evaluate',
      'params': <String, dynamic>{
        'expression': expr,
        'returnByValue': true,
        'awaitPromise': true,
      },
    }));
    await for (final msg in ws.timeout(const Duration(seconds: 10))) {
      final m = jsonDecode(msg as String) as Map<String, dynamic>;
      if (m['id'] == myId) return m;
    }
    return <String, dynamic>{'error': 'timeout'};
  }

  // 导航到章节页
  ws.add(jsonEncode({
    'id': 900,
    'method': 'Page.navigate',
    'params': <String, String>{
      'url': 'https://www.ciweimao.com/chapter/$cid',
    },
  }));
  await Future<void>.delayed(const Duration(seconds: 4));

  // 读取正文区域：刺猬猫正文容器常见 id/class
  final r = await eval('''
    (function(){
      var sels = ['#content','.chapter-content','#chapter-content',
        '.txt-content','#txt_content','.content','article',
        '#book-content','.read-content','#read-content'];
      var out = {};
      out.title = document.title;
      out.url = location.href;
      for (var i=0;i<sels.length;i++){
        var el = document.querySelector(sels[i]);
        if (el){ out[sels[i]] = (el.innerText||'').substring(0,600); }
      }
      // 图片正文
      var imgs = document.querySelectorAll('.chapter-content img, #content img, .content img');
      out.imgCount = imgs.length;
      var arr=[]; for (var j=0;j<imgs.length && j<5;j++){ arr.push(imgs[j].src); }
      out.imgs = arr;
      // 是否提示订阅
      var body = document.body ? document.body.innerText : '';
      out.hasPayHint = /订阅|购买| VIP |白银|金币|解锁/.test(body);
      out.bodyHead = body.substring(0,400);
      return JSON.stringify(out);
    })()
  ''');
  final val = r['result']?['result']?['value'];
  stdout.writeln(val ?? jsonEncode(r));
  await ws.close();
}
