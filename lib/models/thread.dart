import '../utils/html_entities.dart';

class Thread {
  Thread({
    required this.tid,
    required this.subject,
    required this.author,
    required this.authorId,
    required this.dateline,
    required this.views,
    required this.replies,
    required this.fid,
    this.typeId,
    this.typeName,
    this.displayOrder = 0,
    this.readPerm = 0,
    this.lastPost,
    this.lastPoster,
  });

  factory Thread.fromJson(Map<String, dynamic> json) {
    return Thread(
      tid: json['tid']?.toString() ?? '',
      subject: decodeThreadText(json['subject']?.toString() ?? ''),
      author: json['author']?.toString() ?? '',
      authorId: json['authorid']?.toString() ?? '',
      dateline: int.tryParse(json['dbdateline']?.toString() ?? '') ?? 0,
      views: int.tryParse(json['views']?.toString() ?? '') ?? 0,
      replies: int.tryParse(json['replies']?.toString() ?? '') ?? 0,
      fid: json['fid']?.toString() ?? '',
      typeId: json['typeid']?.toString(),
      typeName: json['typename']?.toString(),
      displayOrder: int.tryParse(json['displayorder']?.toString() ?? '') ?? 0,
      readPerm: int.tryParse(json['readperm']?.toString() ?? '') ?? 0,
      lastPost: json['lastpost']?.toString(),
      lastPoster: json['lastposter']?.toString(),
    );
  }

  /// 移动版 API 的标题按 HTML 转义返回（`Slice &amp; Dice`），
  /// 直接显示会露出 `&amp;`。主题列表与帖子详情都走这里。
  static String decodeThreadText(String text) {
    return decodeHtmlEntities(
      text
          .replaceAll('&amp;', '&')
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>'),
    ).replaceAll(RegExp(r'<[^>]+>'), '');
  }

  final String tid;
  final String subject;
  final String author;
  final String authorId;
  final int dateline;
  final int views;
  final int replies;
  final String fid;
  final String? typeId;
  final String? typeName;
  final int displayOrder;
  final int readPerm;
  final String? lastPost;
  final String? lastPoster;

  bool get isSticky => displayOrder > 0;
  bool get hasReadPerm => readPerm > 0;

  Thread copyWith({
    String? tid,
    String? subject,
    String? author,
    String? authorId,
    int? dateline,
    int? views,
    int? replies,
    String? fid,
    String? typeId,
    String? typeName,
    int? displayOrder,
    int? readPerm,
    String? lastPost,
    String? lastPoster,
  }) {
    return Thread(
      tid: tid ?? this.tid,
      subject: subject ?? this.subject,
      author: author ?? this.author,
      authorId: authorId ?? this.authorId,
      dateline: dateline ?? this.dateline,
      views: views ?? this.views,
      replies: replies ?? this.replies,
      fid: fid ?? this.fid,
      typeId: typeId ?? this.typeId,
      typeName: typeName ?? this.typeName,
      displayOrder: displayOrder ?? this.displayOrder,
      readPerm: readPerm ?? this.readPerm,
      lastPost: lastPost ?? this.lastPost,
      lastPoster: lastPoster ?? this.lastPoster,
    );
  }

  Map<String, dynamic> toJson() => {
        'tid': tid,
        'subject': subject,
        'author': author,
        'authorid': authorId,
        'dateline': dateline,
        'views': views,
        'replies': replies,
        'fid': fid,
        if (readPerm > 0) 'readperm': readPerm,
      };
}
