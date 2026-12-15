import 'dart:math';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:fl_chart/fl_chart.dart';
import '../../services/supabase_service.dart';
import '../../models/sensor_log_model.dart';

class TelemetryScreen extends StatefulWidget {
  const TelemetryScreen({super.key});

  @override
  State<TelemetryScreen> createState() => _TelemetryScreenState();
}

class _TelemetryScreenState extends State<TelemetryScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<SupabaseService>().fetchSensorLogs();
    });
  }

  @override
  Widget build(BuildContext context) {
    final service = context.watch<SupabaseService>();
    final logs = service.sensorLogs;
    final isLoading = service.isSensorLogsLoading;

    return Scaffold(
      appBar: AppBar(
        title: const Text('IOT TELEMETRİ & RAPORLAR'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Yenile',
            onPressed: () => service.fetchSensorLogs(),
          ),
        ],
      ),
      body: isLoading && logs.isEmpty
          ? const Center(child: CircularProgressIndicator(color: Color(0xFF00E5FF)))
          : RefreshIndicator(
              color: const Color(0xFF00E5FF),
              onRefresh: () => service.fetchSensorLogs(),
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  // 1. Özet İstatistik Kartları (Metrikler)
                  _buildSummaryCards(logs, service),
                  const SizedBox(height: 16),

                  // 1B. ESP32-S3 FreeRTOS Cekirdek ve RMT Donanim Monitoru
                  if (service.robotState != null) ...[
                    _buildRtosHardwareCard(service),
                    const SizedBox(height: 20),
                  ],

                  // 2. Postür ve Mesafe Çizgi Grafiği (LineChart)
                  _buildPostureLineChartCard(logs),
                  const SizedBox(height: 20),

                  // 3. Saatlik Aktivite ve Hareketlilik Çubuk Grafiği (BarChart)
                  _buildActivityBarChartCard(logs),
                  const SizedBox(height: 20),

                  // 3B. Gece & Uyku Analizi Grafiği
                  _buildSleepChartCard(logs),
                  const SizedBox(height: 20),

                  // 4. Son Telemetri Olay Günlüğü (Event Logs)
                  _buildEventsListCard(logs, service),
                ],
              ),
            ),
    );
  }

  Widget _buildRtosHardwareCard(SupabaseService service) {
    final st = service.robotState!;
    final c0 = st.core0Pct;
    final c1 = st.core1Pct;
    final heapKb = st.heapIntBytes != null ? (st.heapIntBytes! ~/ 1024) : null;
    final lUs = st.rmtLeftUs;
    final rUs = st.rmtRightUs;

    return Card(
      color: const Color(0xFF0F1522),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: const Color(0xFF00E5FF).withAlpha(60)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Expanded(
                  child: Row(
                    children: [
                      Icon(Icons.developer_board, color: Color(0xFF00E5FF), size: 18),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'FREERTOS ÇEKİRDEK & RMT MONİTÖRÜ',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: (st.rmtHw ? Colors.greenAccent : Colors.amber).withAlpha(30),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    st.rmtHw ? 'RMT 1MHz HW' : 'RMT',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: st.rmtHw ? Colors.greenAccent : Colors.amber,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _metricTile(
                    title: 'Core 0 (Bulut/WiFi)',
                    value: c0 != null ? '%$c0' : '-',
                    status: 'ESP32 CPU0',
                    color: const Color(0xFF00E5FF),
                    icon: Icons.memory,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _metricTile(
                    title: 'Core 1 (Yüz/Ses/RMT)',
                    value: c1 != null ? '%$c1' : '-',
                    status: 'ESP32 CPU1',
                    color: Colors.purpleAccent,
                    icon: Icons.speed,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _metricTile(
                    title: 'Dahili SRAM & RMT',
                    value: heapKb != null ? '$heapKb KB' : '-',
                    status: 'L:${lUs ?? 0}µs R:${rUs ?? 0}µs',
                    color: Colors.greenAccent,
                    icon: Icons.storage,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSummaryCards(List<SensorLogModel> logs, SupabaseService service) {
    // Gercek mesafe ortalamasi ve goz sagligi ikazi sayisi (sahte demo yok)
    final distanceLogs = logs.where((l) => l.distanceCm != null && l.distanceCm! > 0 && l.distanceCm! < 300).toList();
    final double? avgDist = distanceLogs.isNotEmpty
        ? distanceLogs.map((l) => l.distanceCm!).reduce((a, b) => a + b) / distanceLogs.length
        : null;

    final postureWarns = logs.where((l) => l.eventType == 'posture_warn').length;
    final isRoomOccupied = service.robotState?.roomOccupied ?? false;

    return Row(
      children: [
        Expanded(
          child: _metricTile(
            title: 'Ort. Ekran Mesafesi',
            value: avgDist != null ? '${avgDist.toStringAsFixed(1)} cm' : '-',
            status: avgDist == null
                ? 'Ölçüm bekleniyor'
                : (avgDist >= 35 ? 'İdeal Mesafe' : 'Göz Sağlığı Riski'),
            color: avgDist == null
                ? Colors.grey
                : (avgDist >= 35 ? Colors.greenAccent : Colors.orangeAccent),
            icon: Icons.visibility,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _metricTile(
            title: 'Oda Varlık & PIR',
            value: isRoomOccupied ? 'Dolu (Aktif)' : 'Masa Başı Boş',
            status: 'PIR Sensörü',
            color: isRoomOccupied ? const Color(0xFF00E5FF) : Colors.grey,
            icon: Icons.sensor_occupied,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _metricTile(
            title: 'Göz Sağlığı İkazı',
            value: '$postureWarns İkaz',
            status: '< 35 cm (5 sn)',
            color: postureWarns > 0 ? Colors.amberAccent : Colors.greenAccent,
            icon: Icons.warning_amber_rounded,
          ),
        ),
      ],
    );
  }

  Widget _metricTile({
    required String title,
    required String value,
    required String status,
    required Color color,
    required IconData icon,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF131A26),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withAlpha(20)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(height: 8),
          Text(
            value,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: color),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 2),
          Text(
            title,
            style: const TextStyle(fontSize: 10, color: Colors.grey),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (status.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              status,
              style: TextStyle(fontSize: 9, color: color.withAlpha(200)),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPostureLineChartCard(List<SensorLogModel> logs) {
    // Son gerçek mesafe ölçümleri (demo/varsayılan çizgi YOK)
    final validLogs = logs
        .where((l) => l.distanceCm != null && l.distanceCm! > 0 && l.distanceCm! < 300)
        .take(16)
        .toList()
        .reversed
        .toList();

    final List<FlSpot> spots = [
      for (int i = 0; i < validLogs.length; i++)
        FlSpot(i.toDouble(), validLogs[i].distanceCm!.clamp(0.0, 120.0)),
    ];

    return Card(
      color: const Color(0xFF131A26),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: Colors.white.withAlpha(20)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Expanded(
                  child: Row(
                    children: [
                      Icon(Icons.show_chart, color: Color(0xFF00E5FF), size: 20),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'EKRAN MESAFESİ & GÖZ SAĞLIĞI (cm)',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, letterSpacing: 0.3),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.redAccent.withAlpha(25),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.redAccent.withAlpha(80)),
                  ),
                  child: const Text(
                    'Eşik: 35 cm',
                    style: TextStyle(fontSize: 11, color: Colors.redAccent, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              'Ultrasonik sensör ile ölçülen gerçek kullanıcı mesafesi. 5 sn boyunca 35 cm altında kalınırsa göz sağlığı uyarısı verilir.',
              style: TextStyle(fontSize: 11, color: Colors.grey),
            ),
            const SizedBox(height: 20),
            if (spots.isEmpty)
              const SizedBox(
                height: 120,
                child: Center(
                  child: Text(
                    'Henüz gerçek mesafe ölçümü kaydedilmedi.\nOdak Modu çalışırken veriler otomatik kaydedilir.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                ),
              )
            else
              SizedBox(
                height: 180,
                child: LineChart(
                  LineChartData(
                    minY: 0,
                    maxY: 120,
                    clipData: const FlClipData.all(),
                    gridData: FlGridData(
                      show: true,
                      drawVerticalLine: false,
                      horizontalInterval: 20,
                      getDrawingHorizontalLine: (val) {
                        if (val == 35 || val == 40) {
                          return const FlLine(color: Colors.redAccent, strokeWidth: 1.3, dashArray: [4, 4]);
                        }
                        return FlLine(color: Colors.white.withAlpha(15), strokeWidth: 1);
                      },
                    ),
                    titlesData: FlTitlesData(
                      rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                      topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                      bottomTitles: AxisTitles(
                        sideTitles: SideTitles(
                          showTitles: true,
                          reservedSize: 24,
                          interval: max(1, (spots.length / 4).ceilToDouble()),
                          getTitlesWidget: (val, meta) {
                            final idx = val.toInt();
                            if (idx < 0 || idx >= validLogs.length) return const SizedBox.shrink();
                            final dt = validLogs[idx].createdAt?.toLocal();
                            final lbl = dt != null ? DateFormat('HH:mm').format(dt) : '#${idx + 1}';
                            return Text(lbl, style: const TextStyle(fontSize: 9, color: Colors.grey));
                          },
                        ),
                      ),
                      leftTitles: AxisTitles(
                        sideTitles: SideTitles(
                          showTitles: true,
                          reservedSize: 34,
                          interval: 30,
                          getTitlesWidget: (val, meta) {
                            return Text(
                              '${val.toInt()}',
                              style: const TextStyle(fontSize: 10, color: Colors.grey),
                            );
                          },
                        ),
                      ),
                    ),
                    borderData: FlBorderData(show: false),
                    lineBarsData: [
                      LineChartBarData(
                        spots: spots,
                        isCurved: spots.length > 2,
                        curveSmoothness: 0.35,
                        color: const Color(0xFF00E5FF),
                        barWidth: 3,
                        isStrokeCapRound: true,
                        dotData: const FlDotData(show: true),
                        belowBarData: BarAreaData(
                          show: true,
                          color: const Color(0xFF00E5FF).withAlpha(35),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildActivityBarChartCard(List<SensorLogModel> logs) {
    // 2 saatlik gerçek aktivite pencereleri (08:00 - 23:59) — sahte bar YOK
    final dayLogs = logs.where((l) => l.eventType != 'sleep_move' && l.eventType != 'sleep_calm' && l.eventType != 'sleep_start').toList();
    final hours = [8, 10, 12, 14, 16, 18, 20, 22];
    final barGroups = hours.map((h) {
      final hourLogs = dayLogs.where((l) {
        final dt = l.createdAt?.toLocal();
        if (dt == null) return false;
        return dt.hour == h || dt.hour == (h + 1) % 24;
      }).length;
      final val = hourLogs > 0 ? min(hourLogs * 20.0, 100.0) : 0.0;

      return BarChartGroupData(
        x: h,
        barRods: [
          BarChartRodData(
            toY: val,
            color: val > 50 ? const Color(0xFF00E5FF) : Colors.cyan.withAlpha(150),
            width: 12,
            borderRadius: BorderRadius.circular(4),
          ),
        ],
      );
    }).toList();

    return Card(
      color: const Color(0xFF131A26),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: Colors.white.withAlpha(20)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Expanded(
                  child: Row(
                    children: [
                      Icon(Icons.bar_chart, color: Color(0xFF00E5FF), size: 20),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'SAATLİK MASA BAŞI HAREKETLİLİK (GERÇEK)',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, letterSpacing: 0.3),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                Text('${dayLogs.length} Kayıt', style: const TextStyle(fontSize: 11, color: Colors.grey)),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              'Günün saatlerine göre robotun kaydettiği gerçek varlık ve sensör olay yoğunluğu.',
              style: TextStyle(fontSize: 11, color: Colors.grey),
            ),
            const SizedBox(height: 20),
            if (dayLogs.isEmpty)
              const SizedBox(
                height: 100,
                child: Center(
                  child: Text(
                    'Henüz gerçek masa başı aktivite kaydı yok.',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                ),
              )
            else
              SizedBox(
                height: 150,
                child: BarChart(
                  BarChartData(
                    maxY: 100,
                    gridData: FlGridData(
                      show: true,
                      drawVerticalLine: false,
                      horizontalInterval: 25,
                      getDrawingHorizontalLine: (val) => FlLine(color: Colors.white.withAlpha(15), strokeWidth: 1),
                    ),
                    titlesData: FlTitlesData(
                      rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                      topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                      leftTitles: AxisTitles(
                        sideTitles: SideTitles(
                          showTitles: true,
                          reservedSize: 36,
                          interval: 50,
                          getTitlesWidget: (val, meta) => Text('%${val.toInt()}', style: const TextStyle(fontSize: 10, color: Colors.grey)),
                        ),
                      ),
                      bottomTitles: AxisTitles(
                        sideTitles: SideTitles(
                          showTitles: true,
                          reservedSize: 24,
                          getTitlesWidget: (val, meta) => Text('${val.toInt().toString().padLeft(2, '0')}:00', style: const TextStyle(fontSize: 9, color: Colors.grey)),
                        ),
                      ),
                    ),
                    borderData: FlBorderData(show: false),
                    barGroups: barGroups,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildSleepChartCard(List<SensorLogModel> logs) {
    final sleepLogs = logs
        .where((l) =>
            l.activeMode.contains('sleep') ||
            l.eventType == 'sleep_move' ||
            l.eventType == 'sleep_calm' ||
            l.eventType == 'sleep_start')
        .toList();

    final nightSlots = [20, 22, 0, 2, 4, 6, 8];
    int totalMoves = 0;
    int totalCalm = 0;
    final barGroups = nightSlots.map((slotH) {
      final slotLogs = sleepLogs.where((l) {
        final dt = l.createdAt?.toLocal();
        if (dt == null) return false;
        return dt.hour == slotH || dt.hour == (slotH + 1) % 24;
      }).toList();
      final moveCnt = slotLogs.where((l) => l.eventType == 'sleep_move' || l.pirMotion).length;
      final calmCnt = slotLogs.where((l) => l.eventType == 'sleep_calm' && !l.pirMotion).length;
      totalMoves += moveCnt;
      totalCalm += calmCnt;
      final val = moveCnt > 0 ? min(moveCnt * 25.0, 100.0) : (calmCnt > 0 ? 8.0 : 0.0);

      return BarChartGroupData(
        x: slotH,
        barRods: [
          BarChartRodData(
            toY: val,
            color: moveCnt >= 3
                ? Colors.amberAccent
                : (moveCnt > 0 ? const Color(0xFF9575CD) : Colors.deepPurple.withAlpha(110)),
            width: 12,
            borderRadius: BorderRadius.circular(4),
          ),
        ],
      );
    }).toList();

    final qualityText = sleepLogs.isEmpty
        ? 'Kayıt Yok'
        : (totalMoves <= 4 ? 'Sakin Uyku' : 'Hareketli Uyku');

    return Card(
      color: const Color(0xFF131A26),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: Colors.deepPurpleAccent.withAlpha(55)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Expanded(
                  child: Row(
                    children: [
                      Icon(Icons.bedtime, color: Colors.deepPurpleAccent, size: 20),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'GECE & UYKU ANALİZİ GRAFİĞİ',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, letterSpacing: 0.3),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.deepPurpleAccent.withAlpha(35),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.deepPurpleAccent.withAlpha(90)),
                  ),
                  child: Text(
                    '$qualityText ($totalMoves Har / $totalCalm Sakin)',
                    style: const TextStyle(fontSize: 10, color: Color(0xFFD1C4E9), fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              'Gece & Uyku Modunda PIR sensörünün kaydettiği gerçek hareket (sleep_move) ve sakin uyku yoğunluğu (20:00 - 09:59).',
              style: TextStyle(fontSize: 11, color: Colors.grey),
            ),
            const SizedBox(height: 20),
            if (sleepLogs.isEmpty)
              const SizedBox(
                height: 100,
                child: Center(
                  child: Text(
                    'Henüz gerçek gece uyku kaydı yok.\nGece & Uyku Modu açıldığında otomatik kaydedilir.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                ),
              )
            else
              SizedBox(
                height: 150,
                child: BarChart(
                  BarChartData(
                    maxY: 100,
                    gridData: FlGridData(
                      show: true,
                      drawVerticalLine: false,
                      horizontalInterval: 25,
                      getDrawingHorizontalLine: (val) => FlLine(color: Colors.white.withAlpha(15), strokeWidth: 1),
                    ),
                    titlesData: FlTitlesData(
                      rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                      topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                      leftTitles: AxisTitles(
                        sideTitles: SideTitles(
                          showTitles: true,
                          reservedSize: 36,
                          interval: 50,
                          getTitlesWidget: (val, meta) => Text('%${val.toInt()}', style: const TextStyle(fontSize: 10, color: Colors.grey)),
                        ),
                      ),
                      bottomTitles: AxisTitles(
                        sideTitles: SideTitles(
                          showTitles: true,
                          reservedSize: 24,
                          getTitlesWidget: (val, meta) => Text(
                            '${val.toInt().toString().padLeft(2, '0')}:00',
                            style: const TextStyle(fontSize: 9, color: Colors.grey),
                          ),
                        ),
                      ),
                    ),
                    borderData: FlBorderData(show: false),
                    barGroups: barGroups,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildEventsListCard(List<SensorLogModel> logs, SupabaseService service) {
    final latest = logs.isNotEmpty ? logs.first : null;
    final latestText = latest != null
        ? (latest.note ?? (latest.distanceCm != null ? 'Mesafe: ${latest.distanceCm} cm' : 'PIR Hareketi'))
        : 'Henüz sensör veya güvenlik kaydı yok.';
    final latestTime = latest?.createdAt != null
        ? DateFormat('HH:mm:ss').format(latest!.createdAt!.toLocal())
        : '--:--';

    return Card(
      color: const Color(0xFF131A26),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: Colors.white.withAlpha(20)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () {
          Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const SensorEventsScreen()),
          );
        },
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.history, color: Color(0xFF00E5FF), size: 20),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'CANLI SENSÖR & GÜVENLİK OLAYLARI',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, letterSpacing: 0.3),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: const Color(0xFF00E5FF).withAlpha(25),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFF00E5FF).withAlpha(70)),
                    ),
                    child: Text(
                      '${logs.length} Kayıt',
                      style: const TextStyle(fontSize: 11, color: Color(0xFF00E5FF), fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: Colors.white.withAlpha(8),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Icon(
                      latest != null && (latest.eventType == 'posture_warn' || latest.eventType == 'intrusion')
                          ? Icons.warning_amber_rounded
                          : Icons.sensors,
                      size: 16,
                      color: latest != null ? const Color(0xFF00E5FF) : Colors.grey,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        latest != null ? 'Son: $latestText ($latestTime)' : latestText,
                        style: const TextStyle(fontSize: 12, color: Colors.white70),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const Icon(Icons.chevron_right, color: Colors.white54, size: 20),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              const Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Text(
                    'Tüm kayıtları görüntülemek ve filtrelemek için dokunun',
                    style: TextStyle(fontSize: 11, color: Color(0xFF00E5FF)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class SensorEventsScreen extends StatefulWidget {
  const SensorEventsScreen({super.key});

  @override
  State<SensorEventsScreen> createState() => _SensorEventsScreenState();
}

class _SensorEventsScreenState extends State<SensorEventsScreen> {
  String _filter = 'all'; // all | alerts | sleep | focus

  @override
  Widget build(BuildContext context) {
    final service = context.watch<SupabaseService>();
    final allLogs = service.sensorLogs;
    final filtered = allLogs.where((log) {
      if (_filter == 'alerts') {
        return log.eventType == 'posture_warn' || log.eventType == 'intrusion';
      }
      if (_filter == 'sleep') {
        return log.activeMode.toLowerCase().contains('sleep') || log.eventType.startsWith('sleep');
      }
      if (_filter == 'focus') {
        return log.activeMode.toLowerCase().contains('focus') || log.eventType.startsWith('pomodoro') || log.eventType == 'posture_warn';
      }
      return true;
    }).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('SENSÖR & GÜVENLİK OLAYLARI'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Yenile',
            onPressed: () => service.fetchSensorLogs(),
          ),
        ],
      ),
      body: Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: [
                _chip('all', 'Tümü (${allLogs.length})'),
                const SizedBox(width: 8),
                _chip('alerts', 'Uyarılar'),
                const SizedBox(width: 8),
                _chip('focus', 'Odak / Mesafe'),
                const SizedBox(width: 8),
                _chip('sleep', 'Uyku'),
              ],
            ),
          ),
          const Divider(height: 1, color: Colors.white12),
          Expanded(
            child: RefreshIndicator(
              color: const Color(0xFF00E5FF),
              onRefresh: () => service.fetchSensorLogs(),
              child: filtered.isEmpty
                  ? ListView(
                      children: const [
                        SizedBox(height: 80),
                        Center(
                          child: Column(
                            children: [
                              Icon(Icons.inbox, size: 42, color: Colors.grey),
                              SizedBox(height: 10),
                              Text('Seçilen filtrede sensör kaydı yok.', style: TextStyle(color: Colors.grey, fontSize: 13)),
                            ],
                          ),
                        ),
                      ],
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.all(16),
                      itemCount: filtered.length,
                      itemBuilder: (context, index) {
                        final log = filtered[index];
                        final dateStr = log.createdAt != null
                            ? DateFormat('dd.MM HH:mm:ss').format(log.createdAt!.toLocal())
                            : '--:--';
                        final isWarn = log.eventType == 'posture_warn' || log.eventType == 'intrusion';
                        final color = isWarn ? Colors.orangeAccent : const Color(0xFF00E5FF);

                        return Container(
                          margin: const EdgeInsets.only(bottom: 10),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          decoration: BoxDecoration(
                            color: const Color(0xFF131A26),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: color.withAlpha(55)),
                          ),
                          child: Row(
                            children: [
                              Icon(isWarn ? Icons.warning_amber_rounded : Icons.sensors, color: color, size: 20),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      log.note ?? (log.distanceCm != null ? 'Mesafe: ${log.distanceCm} cm' : 'PIR Hareketi'),
                                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      'Mod: ${log.activeMode.toUpperCase()} | Olay: ${log.eventType}'
                                      '${log.distanceCm != null ? " | ${log.distanceCm} cm" : ""}',
                                      style: const TextStyle(fontSize: 11, color: Colors.grey),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                dateStr,
                                style: const TextStyle(fontSize: 11, color: Colors.grey, fontFamily: 'monospace'),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _chip(String keyVal, String label) {
    final selected = _filter == keyVal;
    return ChoiceChip(
      label: Text(label, style: const TextStyle(fontSize: 12)),
      selected: selected,
      selectedColor: const Color(0xFF00E5FF).withAlpha(65),
      onSelected: (_) => setState(() => _filter = keyVal),
    );
  }
}
