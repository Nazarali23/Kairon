class SensorLogModel {
  final int? id;
  final DateTime? createdAt;
  final String activeMode;
  final bool pirMotion;
  final double? distanceCm;
  final double? leftCm;
  final double? rightCm;
  final String eventType;
  final String? note;
  final String? userId;

  SensorLogModel({
    this.id,
    this.createdAt,
    this.activeMode = 'normal',
    this.pirMotion = false,
    this.distanceCm,
    this.leftCm,
    this.rightCm,
    this.eventType = 'periodic',
    this.note,
    this.userId,
  });

  factory SensorLogModel.fromJson(Map<String, dynamic> json) {
    return SensorLogModel(
      id: json['id'] as int?,
      createdAt: json['created_at'] != null ? DateTime.tryParse(json['created_at'].toString()) : null,
      activeMode: json['active_mode'] as String? ?? 'normal',
      pirMotion: json['pir_motion'] as bool? ?? false,
      distanceCm: (json['distance_cm'] as num?)?.toDouble(),
      leftCm: (json['left_cm'] as num?)?.toDouble(),
      rightCm: (json['right_cm'] as num?)?.toDouble(),
      eventType: json['event_type'] as String? ?? 'periodic',
      note: json['note'] as String?,
      userId: json['user_id'] as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      if (id != null) 'id': id,
      if (createdAt != null) 'created_at': createdAt!.toIso8601String(),
      'active_mode': activeMode,
      'pir_motion': pirMotion,
      'distance_cm': distanceCm,
      'left_cm': leftCm,
      'right_cm': rightCm,
      'event_type': eventType,
      if (note != null) 'note': note,
      if (userId != null) 'user_id': userId,
    };
  }
}
