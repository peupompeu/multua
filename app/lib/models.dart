class User {
  User({
    required this.id,
    required this.email,
    required this.name,
    required this.role,
    required this.identityStatus,
  });
  final String id;
  final String email;
  final String name;
  final String role;
  final String identityStatus;

  factory User.fromJson(Map<String, dynamic> j) => User(
    id: j['id'],
    email: j['email'],
    name: j['name'],
    role: j['role'],
    identityStatus: j['identity_status'],
  );
}

class CloneProfile {
  CloneProfile({
    required this.id,
    required this.displayName,
    required this.bio,
    required this.status,
    this.persona,
  });
  final String id;
  final String displayName;
  final String bio;
  final String status;
  final Map<String, dynamic>? persona;

  bool get isReady => status == 'ready';

  factory CloneProfile.fromJson(Map<String, dynamic> j) => CloneProfile(
    id: j['id'],
    displayName: j['display_name'],
    bio: j['bio'] ?? '',
    status: j['status'],
    persona: j['persona'] as Map<String, dynamic>?,
  );
}

class Sample {
  Sample({required this.id, required this.source, required this.content});
  final String id;
  final String source;
  final String content;
  factory Sample.fromJson(Map<String, dynamic> j) =>
      Sample(id: j['id'], source: j['source'], content: j['content']);
}

class Conversation {
  Conversation({required this.id, required this.title});
  final String id;
  final String title;
  factory Conversation.fromJson(Map<String, dynamic> j) =>
      Conversation(id: j['id'], title: j['title']);
}

class ChatMessage {
  ChatMessage({required this.role, required this.content});
  final String role; // user | clone
  String content;
  factory ChatMessage.fromJson(Map<String, dynamic> j) =>
      ChatMessage(role: j['role'], content: j['content']);
}

class Channel {
  Channel({
    required this.id,
    required this.name,
    required this.auth,
    required this.capabilities,
    required this.implemented,
    required this.notes,
  });
  final String id;
  final String name;
  final String auth;
  final List<String> capabilities;
  final bool implemented;
  final String notes;
  factory Channel.fromJson(Map<String, dynamic> j) => Channel(
    id: j['id'],
    name: j['name'],
    auth: j['auth'],
    capabilities: List<String>.from(j['capabilities']),
    implemented: j['implemented'],
    notes: j['notes'] ?? '',
  );
}

class Integration {
  Integration({
    required this.id,
    required this.channel,
    required this.status,
    required this.replyMode,
  });
  final String id;
  final String channel;
  final String status;
  final String replyMode;
  factory Integration.fromJson(Map<String, dynamic> j) => Integration(
    id: j['id'],
    channel: j['channel'],
    status: j['status'],
    replyMode: j['reply_mode'],
  );
}
