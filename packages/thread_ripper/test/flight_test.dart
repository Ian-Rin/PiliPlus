import 'package:test/test.dart';
import 'package:thread_ripper/flight_record.dart';
import 'package:thread_ripper/link_speed.dart';

void main() {
  group('RipperLinkSpeed', () {
    final t0 = DateTime(2026, 12, 1, 12);
    DateTime at(int seconds) => t0.add(Duration(seconds: seconds));

    test('nothing is carried until enough was measured', () {
      final speed = RipperLinkSpeed();
      expect(speed.carries(600000, now: t0), isFalse);
      for (var i = 0; i < 3; i++) {
        speed.note(3000, now: at(i * 10));
      }
      expect(speed.median(now: at(30)), isNull);
      expect(speed.carries(600000, now: at(30)), isFalse);
      speed.note(3000, now: at(30));
      expect(speed.median(now: at(31)), 3000);
      expect(speed.carries(600000, now: at(31)), isTrue);
    });

    test('three times the bitrate, by the median', () {
      final speed = RipperLinkSpeed();
      for (final (i, kbps) in [2000, 2100, 1900, 2000].indexed) {
        speed.note(kbps, now: at(i * 10));
      }
      // 660 kbit/s of picture and sound need 1980.
      expect(speed.carries(660000, now: at(40)), isTrue);
      expect(speed.carries(700000, now: at(40)), isFalse);
      // A stream that states no bitrate is not started on.
      expect(speed.carries(0, now: at(40)), isFalse);
    });

    test('a window that straddled an outage, or a burst, does not move it', () {
      final speed = RipperLinkSpeed();
      for (final (i, kbps) in [3000, 3100, 40, 2900, 9000, 3000].indexed) {
        speed.note(kbps, now: at(i * 10));
      }
      expect(speed.median(now: at(60)), 3000);
    });

    test('what was measured long ago is not the link now', () {
      final speed = RipperLinkSpeed();
      for (var i = 0; i < 6; i++) {
        speed.note(3000, now: at(i * 10));
      }
      expect(speed.carries(600000, now: at(9 * 60)), isTrue);
      // The first of them are ten minutes old: four are left, then three.
      expect(speed.carries(600000, now: at(10 * 60 + 20)), isTrue);
      expect(speed.carries(600000, now: at(10 * 60 + 31)), isFalse);
    });

    // 360P, 480P, 720P and 1080P, each with 64 kbit/s of sound.
    const offered = [
      (quality: 80, bandwidth: 2564000),
      (quality: 64, bandwidth: 1364000),
      (quality: 32, bandwidth: 664000),
      (quality: 16, bandwidth: 364000),
    ];

    test('the best quality the link carries, however many steps up', () {
      final speed = RipperLinkSpeed(headroom: 2);
      // Nothing known: the lowest.
      expect(speed.pick(offered, now: t0), 16);
      for (var i = 0; i < 4; i++) {
        speed.note(3000, now: at(i * 10));
      }
      // 3000 carries 1364 twice over, not 2564.
      expect(speed.pick(offered, now: at(40)), 64);
      // At twice the speed, half as much.
      expect(speed.pick(offered, rate: 2, now: at(40)), 32);
      // Slower than it is made needs no less.
      expect(speed.pick(offered, rate: 0.5, now: at(40)), 64);
      for (var i = 0; i < 8; i++) {
        speed.note(6000, now: at(40 + i * 10));
      }
      expect(speed.pick(offered, now: at(120)), 80);
      // Never above the quality set, which is the first offered.
      expect(speed.pick(offered.sublist(2), now: at(120)), 32);
      // After a quality that did not play: the lowest, for [rest].
      speed.failed(now: at(120));
      expect(speed.pick(offered, now: at(121)), 16);
    });

    test('down to what the link does now, or to the lowest', () {
      final speed = RipperLinkSpeed(headroom: 2);
      // 1500 carries 664 twice over.
      expect(speed.lowerFrom(offered, 80, kbps: 1500), 32);
      expect(speed.lowerFrom(offered, 80, kbps: 3000), 64);
      // Never to the quality it is on, whatever the speed says.
      expect(speed.lowerFrom(offered, 64, kbps: 9000), 32);
      expect(speed.lowerFrom(offered, 80, kbps: 1500, rate: 2), 16);
      // Unknown: the one below. Too little for any: the lowest.
      expect(speed.lowerFrom(offered, 80), 64);
      expect(speed.lowerFrom(offered, 64), 32);
      expect(speed.lowerFrom(offered, 80, kbps: 100), 16);
      // Nothing below the lowest, and nothing for a quality not offered.
      expect(speed.lowerFrom(offered, 16, kbps: 1500), isNull);
      expect(speed.lowerFrom(offered, 112, kbps: 1500), isNull);
    });

    test('nothing known: what played last, or the best below it', () {
      final speed = RipperLinkSpeed(headroom: 2);
      expect(speed.pick(offered, now: at(0)), 16);
      expect(speed.pick(offered, held: 64, now: at(0)), 64);
      // Not offered (a quality above the one set): the best below it.
      expect(speed.pick(offered, held: 112, now: at(0)), 80);
      expect(speed.pick(offered, held: 74, now: at(0)), 64);
      expect(speed.pick(offered, held: 6, now: at(0)), 16);
      // Known, and the speeds decide, up or down.
      for (var i = 0; i < 4; i++) {
        speed.note(1500, now: at(i * 10));
      }
      expect(speed.pick(offered, held: 80, now: at(40)), 32);
      expect(speed.pick(offered, held: 16, now: at(40)), 32);
    });

    test('a raise taken back is not tried again for ten minutes', () {
      final speed = RipperLinkSpeed();
      for (var i = 0; i < 6; i++) {
        speed.note(3000, now: at(i * 10));
      }
      speed.failed(now: at(60));
      // Forgotten, and measured anew.
      for (var i = 0; i < 6; i++) {
        speed.note(3000, now: at(70 + i * 10));
      }
      expect(speed.median(now: at(130)), 3000);
      expect(speed.carries(600000, now: at(130)), isFalse);
      expect(speed.carries(600000, now: at(60 + 10 * 60 - 1)), isFalse);
      expect(speed.carries(600000, now: at(60 + 10 * 60 + 1)), isTrue);
    });
  });

  group('FlightRecord', () {
    test('a line: fields in order, a value one word', () {
      expect(
        FlightRecord.line(DateTime(2026, 12, 1, 9, 5, 3), 'open', {
          'q': 16,
          'up': false,
          'so': true,
          'skipped': null,
          'note': 'two words',
        }),
        '09:05:03 open q=16 up=0 so=1 note=two_words',
      );
      expect(FlightRecord.day(DateTime(2026, 12, 1), 'v1'), '# 2026-12-01 v1');
      expect(FlightRecord.spread([5, 1, 9, 3]), '5/9/9');
      expect(FlightRecord.spread([]), '0/0/0');
    });

    test('the link by its heartbeat: outages and their lengths', () {
      final text = FlightRecord.summary([
        '# 2026-12-01 v1',
        '12:00:00 hb 700',
        '12:00:15 hb 650',
        '12:00:30 hb x',
        '12:00:45 hb x',
        '12:01:00 hb 800',
        '12:01:15 hb 720',
        // The app was away for ten minutes: not an outage.
        '12:11:15 hb 690',
        '12:11:30 hb x',
        '12:11:45 hb 710',
      ]);
      expect(text, contains('共 9 次'));
      expect(text, contains('失败 33.3%'));
      expect(text, contains('最小 650'));
      // From the last one that answered to the next: 45 s, then 30 s.
      expect(text, contains('断网：2 次'));
      expect(text, contains('最长 45 秒'));
      expect(text, contains('合计 75 秒'));
    });

    test('a phone that changes its time zone on the way', () {
      // Three hours back at 21:30 (a flight's record did that, without the
      // second head): the times go on from each other, an outage across
      // the change is as long as it was, and the record is as long.
      final text = FlightRecord.summary([
        '# 2026-11-28 v1 2.2.1 ios UTC+11',
        '21:00:00 hb 900',
        '21:29:45 hb 950',
        '21:30:00 hb x',
        '# 2026-11-28 v1 2.2.1 ios UTC+8',
        '18:30:15 hb x',
        '18:30:30 hb 900',
        '19:00:00 hb 900',
      ]);
      expect(text, contains('跨 60.0 分钟'));
      expect(text, contains('断网：1 次'));
      expect(text, contains('最长 45 秒'));
    });

    test(
      'an outage the record ends in, or the app left in, is not counted',
      () {
        final text = FlightRecord.summary([
          '# 2026-12-01',
          '12:00:00 hb 700',
          '12:00:15 hb x',
          '12:10:00 hb 700',
          '12:10:15 hb x',
        ]);
        expect(text, contains('断网：没有记到一次完整的'));
      },
    );

    test('playback, the proxy, the API, and what happened', () {
      final text = FlightRecord.summary([
        '# 2026-12-01',
        '23:59:40 open q=16 so=0 px=1 kb=364',
        '23:59:49 first ms=9000',
        '23:59:50 play ms=10000',
        '23:59:50 s pos=1 buf=20 w=0 idle=0 rx=1200 gone=0',
        // Past midnight.
        '00:00:00 s pos=11 buf=90 w=0 idle=0 rx=1000 gone=0',
        '00:00:10 s pos=21 buf=600 w=0 idle=1 rx=300 gone=8',
        '00:00:20 s pos=21 buf=0 w=1 idle=0 rx=0 gone=12',
        '00:00:32 stall ms=12000 gone=9',
        '00:00:40 px req=40 err=4 to=3 cut=1 fb=700/1500/4000 sil=9000 kb=2048',
        '00:00:41 sp kb=900 c=4 su=1',
        '00:00:42 sp kb=5000 c=4 su=0',
        '00:00:43 sp kb=1100 c=4 su=1',
        '00:00:44 sp kb=1000 c=4 su=1',
        '00:00:45 sp kb=1500 c=6 su=1',
        '00:01:40 px req=30 err=0 to=0 cut=0 fb=900/5800/7600 sil=2000 kb=1024',
        '00:02:40 px req=30 err=0 to=0 cut=0 fb=600/1200/1300 sil=2000 kb=1024',
        '00:00:40 api n=5 err=1 ms=900/2500',
        '00:00:50 seek ms=4000 gone=0 pos=300',
        '00:01:00 ev raise q=32 kbps=2900 kb=600',
        '00:01:00 open q=32 so=0 px=1 kb=664',
        '00:01:05 first ms=5000',
        '00:01:30 ev down q=16',
        '00:02:00 ev giveup wait=20',
        '00:02:01 open q=16 so=1 px=1 kb=64',
        '00:02:10 tune time p90=900 to=0 fb=8000 stall=8000 hedge=3000/2000 gap=1500',
        '00:02:20 tune conn 4>2 4=1000 2=? 6=?',
        '00:02:30 tune conn 2>6 4=1000 2=900 6=?',
        '00:02:40 tune buffer out=300 secs=720',
        '00:03:00 probe tcp=3/4/3 rtt=640/700/910',
      ]);
      expect(text, contains('跨 3.3 分钟'));
      expect(text, contains('打开 3 个视频（升一档 1，只放声音 1，不走代理 0）'));
      expect(text, contains('起播：2 次，中位 9.0 / 九成 9.0 / 最长 9.0 秒'));
      expect(text, contains('开始播放（含只放声音，精确到秒）：1 次，中位 10'));
      expect(text, contains('卡顿：1 次，共 12 秒（其中断网 9 秒）'));
      expect(text, contains('在等下载的占 25.0%'));
      expect(text, contains('跳转后等待：1 次，中位 4.0 / 最长 4.0 秒'));
      // Only while the player still took all that came.
      expect(text, contains('共 2 个）：一成 1000 / 中位 1200'));
      expect(text, contains('代理请求：100 个，失败 4.0%（超时 3），因重复被取消 1'));
      // The usual minute, and the worst one beside it.
      expect(
        text,
        contains('首字节 中位 700 / 九成 1500（最慢的一分钟 5800） / 最大 7600 毫秒'),
      );
      expect(text, contains('最长静默 9.0 秒'));
      expect(text, contains('共收 4.0 MiB'));
      expect(
        text,
        contains(
          '代理测速（播放器等着下载时，按连接数）：'
          '4 条 中位 1000〔3 个〕，6 条 中位 1500〔1 个〕 kbit/s'
          '；下载比播放快时另有 1 个',
        ),
      );
      expect(text, contains('接口请求：5 个，失败 20.0%；中位 900 / 九成 2500 毫秒'));
      expect(text, contains('升一档 1，升档后退回 1'));
      expect(text, contains('放弃画面 1'));
      expect(text, contains('自动调参：4 次'));
      expect(text, contains('连接数（2>6 4=1000 2=900 6=?）'));
      expect(text, contains('缓冲（out=300 secs=720）'));
      expect(text, contains('超时（p90=900 to=0 fb=8000'));
      expect(text, contains('网络测试：tcp=3/4/3 rtt=640/700/910'));
    });

    test('lines that are not the record are passed over', () {
      final text = FlightRecord.summary(['', 'nonsense', 'xx:yy:zz hb 1', '#']);
      expect(text, contains('0 行'));
      expect(text, contains('没有心跳记录'));
    });
  });
}
