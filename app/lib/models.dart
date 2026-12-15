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
    this.onboarded = true,
  });
  final String id;
  final String displayName;
  final String bio;
  final String status;
  final Map<String, dynamic>? persona;

  /// false enquanto a conversa de apresentação não termina.
  final bool onboarded;

  // Durante um retreino (status training) o clone continua conversando com a persona atual.
  bool get isReady => status == 'ready' || persona != null;

  factory CloneProfile.fromJson(Map<String, dynamic> j) => CloneProfile(
    id: j['id'],
    displayName: j['display_name'],
    bio: j['bio'] ?? '',
    status: j['status'],
    persona: j['persona'] as Map<String, dynamic>?,
    onboarded: !j.containsKey('onboarded_at') || j['onboarded_at'] != null,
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
    this.account,
    this.lastSyncAt,
    this.lastError,
    this.pendingDrafts = 0,
  });
  final String id;
  final String channel;
  final String status;
  final String replyMode;
  final String? account;
  final DateTime? lastSyncAt;
  final String? lastError;
  final int pendingDrafts;

  bool get connected => status == 'connected';

  factory Integration.fromJson(Map<String, dynamic> j) => Integration(
    id: j['id'],
    channel: j['channel'],
    status: j['status'],
    replyMode: j['reply_mode'],
    account: j['external_account_id'],
    lastSyncAt: _date(j['last_sync_at']),
    lastError: j['last_error'],
    pendingDrafts: (j['pending_drafts'] as num?)?.toInt() ?? 0,
  );
}

/// Resposta que o clone preparou num canal e espera aprovação.
class Draft {
  Draft({
    required this.id,
    required this.channel,
    required this.contact,
    required this.incoming,
    required this.content,
    required this.status,
    required this.createdAt,
    this.error,
  });
  final String id;
  final String channel;
  final String? contact;
  final String? incoming;
  final String content;
  final String status;
  final String? error;
  final DateTime createdAt;
  factory Draft.fromJson(Map<String, dynamic> j) => Draft(
    id: j['id'],
    channel: j['channel'],
    contact: j['contact_name'],
    incoming: j['incoming'],
    content: j['content'],
    status: j['status'],
    error: j['error'],
    createdAt: _date(j['created_at'])!,
  );
}

class MediaJob {
  MediaJob({
    required this.id,
    required this.modality,
    required this.prompt,
    required this.status,
    required this.createdAt,
    this.mime,
    this.error,
    this.report,
    this.options = const {},
    this.voiceName,
  });
  final String id;
  final String modality;
  final String prompt;
  final String status;
  final String? mime;
  final String? error;
  final DateTime createdAt;

  /// Letra à mão: caracteres improvisados, amostras escassas e a comparação.
  final Map<String, dynamic>? report;
  final Map<String, dynamic> options;

  /// Nome de quem é a voz, quando o áudio foi gerado com a voz de outra pessoa.
  final String? voiceName;
  bool get pending => status == 'queued' || status == 'running';
  factory MediaJob.fromJson(Map<String, dynamic> j) => MediaJob(
    id: j['id'],
    modality: j['modality'],
    prompt: j['prompt'],
    status: j['status'],
    mime: j['result_mime'],
    error: j['error'],
    createdAt: _date(j['created_at'])!,
    report: (j['report'] as Map?)?.cast<String, dynamic>(),
    options: (j['options'] as Map?)?.cast<String, dynamic>() ?? const {},
    voiceName: j['voice_name'],
  );
}

/// Amostra de voz ou foto do rosto usada como referência na geração.
class MediaReference {
  MediaReference({
    required this.id,
    required this.kind,
    required this.mime,
    required this.bytes,
    this.transcript,
    this.source = 'upload',
    this.meta = const {},
  });
  final String id;
  final String kind;
  final String mime;
  final int bytes;
  final String? transcript;
  final String source;
  final Map<String, dynamic> meta;
  factory MediaReference.fromJson(Map<String, dynamic> j) => MediaReference(
    id: j['id'],
    kind: j['kind'],
    mime: j['mime'],
    bytes: (j['bytes'] as num).toInt(),
    transcript: j['transcript'],
    source: j['source'] ?? 'upload',
    meta: (j['meta'] as Map?)?.cast<String, dynamic>() ?? const {},
  );
}

/// Uma atualização do perfil da voz: a semelhança com a voz real antes e depois,
/// medidas com as mesmas frases.
class VoiceVersion {
  VoiceVersion.fromJson(Map<String, dynamic> j)
    : seconds = (j['seconds'] as num).toDouble(),
      before = (j['before'] as num).toDouble(),
      similarity = (j['similarity'] as num).toDouble(),
      createdAt = DateTime.parse(j['created_at']).toLocal();
  final double seconds, before, similarity;
  final DateTime createdAt;
}

DateTime? _date(dynamic v) => v == null ? null : DateTime.parse(v).toLocal();

/// Uma fonte de onde o clone absorve o jeito da pessoa.
class AbsorbSource {
  AbsorbSource.fromJson(Map<String, dynamic> j)
    : id = j['id'],
      group = j['group'],
      name = j['name'],
      detail = j['detail'],
      runsOn = j['runs_on'],
      channel = j['channel'],
      biometric = j['biometric'] == true,
      available = j['available'] == true,
      enabled = j['enabled'] == true,
      samples = (j['samples'] ?? 0) as int,
      media = (j['media'] ?? 0) as int,
      lastRunAt = j['last_run_at'] == null
          ? null
          : DateTime.parse(j['last_run_at']).toLocal(),
      lastError = j['last_error'];

  final String id, group, name, detail, runsOn;
  final String? channel, lastError;
  final bool biometric, available, enabled;
  final int samples, media;
  final DateTime? lastRunAt;

  bool get onMac => runsOn == 'mac';
  int get total => samples + media;
}

class AbsorbState {
  AbsorbState.fromJson(Map<String, dynamic> j)
    : sources = (j['sources'] as List)
          .map((s) => AbsorbSource.fromJson(Map<String, dynamic>.from(s)))
          .toList(),
      autoTrain = j['auto_train'] == true,
      pending = (j['pending_samples'] ?? 0) as int,
      retrainAt = (j['retrain_at'] ?? 10) as int;

  final List<AbsorbSource> sources;
  final bool autoTrain;
  final int pending, retrainAt;

  AbsorbSource? byId(String id) {
    for (final s in sources) {
      if (s.id == id) return s;
    }
    return null;
  }

  Iterable<AbsorbSource> group(String g) => sources.where((s) => s.group == g);
}

class ReadingPhrase {
  ReadingPhrase.fromJson(Map<String, dynamic> j)
    : id = j['id'],
      text = j['text'],
      done = j['done'] == true,
      consent = j['consent'] == true;
  final String id, text;
  final bool done;

  /// A frase de consentimento que a dona da voz lê (vozes de outras pessoas).
  final bool consent;
}

/// Voz de outra pessoa (amigo, namorada, família) cadastrada na conta. Só fica
/// ativa depois que a própria pessoa grava o consentimento, e só serve dentro
/// do app: ligação com o clone e áudios do Estúdio.
class VoiceProfile {
  VoiceProfile.fromJson(Map<String, dynamic> j)
    : id = j['id'],
      name = j['name'],
      relation = j['relation'] ?? 'amigo',
      status = j['status'],
      consentText = j['consent_text'] ?? '',
      consentedAt = _date(j['consented_at']),
      clips = (j['clips'] as num?)?.toInt() ?? 0,
      seconds = (j['seconds'] as num?)?.toDouble() ?? 0;
  final String id, name, relation, status, consentText;
  final DateTime? consentedAt;
  final int clips;
  final double seconds;

  bool get active => status == 'active';
  bool get consented => consentedAt != null;
  String get firstName => name.split(' ').first;

  String get relationLabel => switch (relation) {
    'namorada' => 'Namorada',
    'namorado' => 'Namorado',
    'familia' => 'Família',
    'colega' => 'Colega',
    'outro' => 'Outra pessoa',
    _ => 'Amigo',
  };
}
