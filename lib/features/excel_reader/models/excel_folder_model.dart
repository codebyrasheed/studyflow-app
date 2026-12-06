/// A locally saved Android document-tree reference for Excel Reader.
class ExcelFolderModel {
  final String uri;
  final String name;
  final bool available;

  const ExcelFolderModel({
    required this.uri,
    required this.name,
    required this.available,
  });

  factory ExcelFolderModel.fromJson(Map<String, dynamic> json) =>
      ExcelFolderModel(
        uri: json['uri'] as String? ?? '',
        name: json['name'] as String? ?? 'Selected folder',
        available: json['available'] as bool? ?? false,
      );

  Map<String, dynamic> toJson() => {
        'uri': uri,
        'name': name,
      };

  ExcelFolderModel copyWith({bool? available}) => ExcelFolderModel(
        uri: uri,
        name: name,
        available: available ?? this.available,
      );
}
