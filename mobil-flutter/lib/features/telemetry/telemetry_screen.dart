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
            icon: const Icon(Icons.auto_graph, color: Color(0xFF00E5FF)),
            tooltip: 'Örnek Demo Telemetri Yükle',
            onPressed: () async {
              final ok = await service.generateDemoSensorData();
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    backgroundColor: ok ? Colors.green : Colors.redAccent,
                    content: Text(ok ? '24 saatlik telemetri verisi üretildi!' : 'Veri üretilemedi: ${service.errorMessage ?? ""}'),
                  ),
                );
              }
            },
          ),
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
    // Mesafe ortalaması ve ikaz hesabı
    final distanceLogs = logs.where((l) => l.distanceCm != null && l.distanceCm! > 0).toList();
    final double avgDist = distanceLogs.isNotEmpty
        ? distanceLogs.map((l) => l.distanceCm!).reduce((a, b) => a + b) / distanceLogs.length
        : 42.0;

    final postureWarns = logs.where((l) => l.eventType == 'posture_warn' || (l.distanceCm != null && l.distanceCm! < 35.0)).length;
    final isRoomOccupied = service.robotState?.roomOccupied ?? false;

    return Row(
      children: [
        Expanded(
          child: _metricTile(
            title: 'Ort. Postür Mesafesi',
            value: '${avgDist.toStringAsFixed(1)} cm',
            status: avgDist >= 35 ? 'İdeal Ergonomi' : 'Kamburlaşma Riski',
            color: avgDist >= 35 ? Colors.greenAccent : Colors.orangeAccent,
            icon: Icons.straighten,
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
            title: 'Postür İkaz Sayısı',
            value: '$postureWarns İkaz',
            status: '< 35 cm Uyarısı',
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
    // Son 10-15 ölçümü zaman sırasına diz
    final validLogs = logs.where((l) => l.distanceCm != null && l.distanceCm! > 0).take(12).toList().reversed.toList();

    List<FlSpot> spots = [];
    if (validLogs.isNotEmpty) {
      for (int i = 0; i < validLogs.length; i++) {
        spots.add(FlSpot(i.toDouble(), validLogs[i].distanceCm!.clamp(0.0, 100.0)));
      }
    } else {
      // Varsayılan sağlıklı demo çizgisi
      final defaults = [42.0, 44.0, 39.0, 33.0, 41.0, 38.0, 46.0];
      for (int i = 0; i < defaults.length; i++) {
        spots.add(FlSpot(i.toDouble(), defaults[i]));
      }
    }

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
                          'POSTÜR & EKRAN MESAFESİ (cm)',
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
              'Ultrasonik sensör ile ölçülen kullanıcı mesafesi. 35 cm altındaki değerler kamburlaşma uyarısı tetikler.',
              style: TextStyle(fontSize: 11, color: Colors.grey),
            ),
            const SizedBox(height: 20),
            SizedBox(
              height: 180,
              child: LineChart(
                LineChartData(
                  minY: 0,
                  maxY: 100,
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
                        interval: 2,
                        getTitlesWidget: (val, meta) {
                          return Text(
                            'T-${val.toInt()}',
                            style: const TextStyle(fontSize: 10, color: Colors.grey),
                          );
                        },
                      ),
                    ),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 34,
                        interval: 25,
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
                      isCurved: true,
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
    // Saatlik hareketlilik çubukları (09:00 - 18:00)
    final hours = [9, 11, 13, 15, 17, 19];
    final barGroups = hours.map((h) {
      final hourLogs = logs.where((l) => l.createdAt != null && l.createdAt!.hour == h).length;
      final val = hourLogs > 0 ? min(hourLogs * 25.0, 100.0) : (h % 2 == 0 ? 60.0 : 35.0);

      return BarChartGroupData(
        x: h,
        barRods: [
          BarChartRodData(
            toY: val,
            color: val > 50 ? const Color(0xFF00E5FF) : Colors.cyan.withAlpha(120),
            width: 14,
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
            const Row(
              children: [
                Icon(Icons.bar_chart, color: Color(0xFF00E5FF), size: 20),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'SAATLİK MASA BAŞI HAREKETLİLİK (% DOLULUK)',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, letterSpacing: 0.3),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              'Günün saatlerine göre PIR sensörü hareketlilik yoğunluğu analizi.',
              style: TextStyle(fontSize: 11, color: Colors.grey),
            ),
            const SizedBox(height: 20),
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
                        getTitlesWidget: (val, meta) => Text('${val.toInt().toString().padLeft(2, '0')}:00', style: const TextStyle(fontSize: 10, color: Colors.grey)),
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
        .where((l) => l.activeMode.contains('sleep') || l.eventType == 'sleep_move')
        .toList();

    final nightSlots = [22, 0, 2, 4, 6, 8];
    int totalMoves = 0;
    final barGroups = nightSlots.map((slotH) {
      final cnt = sleepLogs.where((l) {
        final dt = l.createdAt?.toLocal();
        if (dt == null) return false;
        return dt.hour == slotH || dt.hour == (slotH + 1) % 24;
      }).length;
      totalMoves += cnt;
      final val = sleepLogs.isNotEmpty
          ? min(cnt * 30.0 + 10.0, 100.0)
          : ((slotH == 0 || slotH == 4) ? 45.0 : 18.0);

      return BarChartGroupData(
        x: slotH,
        barRods: [
          BarChartRodData(
            toY: val,
            color: val > 55 ? Colors.amberAccent : const Color(0xFF9575CD),
            width: 14,
            borderRadius: BorderRadius.circular(4),
          ),
        ],
      );
    }).toList();

    final qualityText = sleepLogs.isEmpty
        ? 'Kayıt Bekleniyor'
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
                    '$qualityText (${sleepLogs.length})',
                    style: const TextStyle(fontSize: 10, color: Color(0xFFD1C4E9), fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              'Gece & Uyku Modunda PIR sensörü tarafından algılanan dönme ve hareket yoğunluğu (22:00 - 08:00).',
              style: TextStyle(fontSize: 11, color: Colors.grey),
            ),
            const SizedBox(height: 20),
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
                          style: const TextStyle(fontSize: 10, color: Colors.grey),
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
                      Icon(Icons.history, color: Color(0xFF00E5FF), size: 20),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'CANLI SENSÖR & GÜVENLİK OLAY GÜNLÜĞÜ',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, letterSpacing: 0.3),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${logs.length} Kayıt',
                  style: const TextStyle(fontSize: 11, color: Colors.grey),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Divider(height: 1, color: Colors.white12),
            const SizedBox(height: 8),
            if (logs.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: Column(
                    children: [
                      const Icon(Icons.inbox, size: 40, color: Colors.grey),
                      const SizedBox(height: 8),
                      const Text('Henüz sensör log kaydı bulunmuyor.', style: TextStyle(color: Colors.grey, fontSize: 12)),
                      const SizedBox(height: 12),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF00E5FF),
                          foregroundColor: Colors.black,
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                        ),
                        icon: const Icon(Icons.auto_graph, size: 16),
                        label: const Text('Demo Verisi Üret'),
                        onPressed: () => service.generateDemoSensorData(),
                      ),
                    ],
                  ),
                ),
              )
            else
              ...logs.take(15).map((log) {
                final dateStr = log.createdAt != null ? DateFormat('HH:mm:ss').format(log.createdAt!.toLocal()) : '--:--';
                final isWarn = log.eventType == 'posture_warn' || log.eventType == 'intrusion';
                final color = isWarn ? Colors.orangeAccent : Colors.cyan;

                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.white.withAlpha(8),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: color.withAlpha(40)),
                  ),
                  child: Row(
                    children: [
                      Icon(isWarn ? Icons.warning_amber_rounded : Icons.sensors, color: color, size: 18),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              log.note ?? (log.distanceCm != null ? 'Mesafe: ${log.distanceCm} cm' : 'PIR Hareketi'),
                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              'Mod: ${log.activeMode.toUpperCase()} | Olay: ${log.eventType}',
                              style: const TextStyle(fontSize: 10, color: Colors.grey),
                            ),
                          ],
                        ),
                      ),
                      Text(
                        dateStr,
                        style: const TextStyle(fontSize: 11, color: Colors.grey, fontFamily: 'monospace'),
                      ),
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }
}
