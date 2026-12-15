#version 460 core
#include <flutter/runtime_effect.glsl>

// Tinta viva da Multua.
//
// Um único shader pinta, pixel a pixel, uma mancha de Rorschach feita de
// pigmento: lavagens de aquarela que se deformam, cacos de papel recortado
// num caleidoscópio e nanquim de linhas finas. Os elementos vêm das
// referências do Pedro e convivem na mesma dobra: tudo é espelhado no eixo
// vertical (Rorschach), parte em quatro (mandala) e parte em setores
// (caleidoscópio). O tempo entra em todos os campos, então nada fica parado.

precision highp float;

uniform vec2 uSize;    // tamanho do quadro em pixels
uniform float uTime;   // fase da animação (segundos, já com a velocidade)
uniform float uSeed;   // semente: cada pessoa tem a sua mancha
uniform vec3 uMix;     // peso das famílias: aquarela, papel, nanquim
uniform float uEnergy; // 0 parado, 1 pensando
uniform float uZoom;   // quanto do campo cabe no lado menor (1.25 = mancha inteira)
uniform float uFold;   // 0 só espelho, 1 caleidoscópio aberto
uniform float uGhost;  // 1 = só o contorno (clone sem treino)
uniform float uSpread; // 1 = tinta se espalhando (aprendendo)
uniform float uAlpha;  // opacidade geral
uniform float uDisc;   // 1 = some suave fora do disco (presença)
uniform float uOrn;    // 0 = só a mancha, 1 = com a mandala em volta
uniform vec3 uCa;      // pigmento principal
uniform vec3 uCb;      // segundo pigmento
uniform vec3 uCc;      // acento
uniform vec3 uCd;      // frio (papel)

out vec4 fragColor;

const float PI = 3.14159265;
const vec3 INK = vec3(0.96, 0.95, 0.91);

// ---------- ruído ----------

float h11(float n) { return fract(sin(n * 127.1) * 43758.5453); }

float h21(vec2 p) {
  vec3 p3 = fract(vec3(p.xyx) * 0.1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}

vec2 h22(vec2 p) {
  vec3 p3 = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.xx + p3.yz) * p3.zy);
}

float vn(vec2 p) {
  vec2 i = floor(p);
  vec2 f = fract(p);
  f = f * f * (3.0 - 2.0 * f);
  return mix(mix(h21(i), h21(i + vec2(1.0, 0.0)), f.x),
             mix(h21(i + vec2(0.0, 1.0)), h21(i + vec2(1.0, 1.0)), f.x), f.y);
}

float fbm(vec2 p) {
  float a = 0.5;
  float s = 0.0;
  for (int i = 0; i < 4; i++) {
    s += a * vn(p);
    p = mat2(1.6, 1.2, -1.2, 1.6) * p;
    a *= 0.5;
  }
  return s / 0.9375;
}

float fbm3(vec2 p) {
  return (vn(p) * 0.58 + vn(mat2(1.6, 1.2, -1.2, 1.6) * p + 3.1) * 0.29 +
          vn(mat2(-0.56, 3.84, -3.84, -0.56) * p + 7.7) * 0.13);
}

float fbm2(vec2 p) {
  return (vn(p) * 0.6 + vn(mat2(1.6, 1.2, -1.2, 1.6) * p + 3.1) * 0.4);
}

mat2 rot(float a) {
  float c = cos(a);
  float s = sin(a);
  return mat2(c, -s, s, c);
}

// ---------- formas ----------

float sdTri(vec2 p, vec2 p0, vec2 p1, vec2 p2) {
  vec2 e0 = p1 - p0;
  vec2 e1 = p2 - p1;
  vec2 e2 = p0 - p2;
  vec2 v0 = p - p0;
  vec2 v1 = p - p1;
  vec2 v2 = p - p2;
  vec2 q0 = v0 - e0 * clamp(dot(v0, e0) / dot(e0, e0), 0.0, 1.0);
  vec2 q1 = v1 - e1 * clamp(dot(v1, e1) / dot(e1, e1), 0.0, 1.0);
  vec2 q2 = v2 - e2 * clamp(dot(v2, e2) / dot(e2, e2), 0.0, 1.0);
  float s = sign(e0.x * e2.y - e0.y * e2.x);
  vec2 d = min(min(vec2(dot(q0, q0), s * (v0.x * e0.y - v0.y * e0.x)),
                   vec2(dot(q1, q1), s * (v1.x * e1.y - v1.y * e1.x))),
               vec2(dot(q2, q2), s * (v2.x * e2.y - v2.y * e2.x)));
  return -sqrt(d.x) * sign(d.y);
}

// Lente (vesica) deitada: meia largura a, meia altura b.
float sdLens(vec2 p, float a, float b) {
  p = abs(p);
  float d = (a * a - b * b) / (2.0 * b);
  float R = d + b;
  vec2 tip = vec2(a, 0.0);
  float inside = length(p + vec2(0.0, d)) - R;
  float k = (p.x - a) * d - p.y * a; // além da ponta?
  return k > 0.0 ? length(p - tip) : inside;
}

float sdSeg(vec2 p, vec2 a, vec2 b) {
  vec2 pa = p - a;
  vec2 ba = b - a;
  return length(pa - ba * clamp(dot(pa, ba) / dot(ba, ba), 0.0, 1.0));
}

float smin(float a, float b, float k) {
  float h = clamp(0.5 + 0.5 * (b - a) / k, 0.0, 1.0);
  return mix(b, a, h) - k * h * (1.0 - h);
}

// Traço fino com antisserrilhado: mais fino que um pixel vira mais claro.
float ln(float d, float w, float px) {
  float ww = max(w, px * 0.55);
  return (w / ww) * smoothstep(ww + px, ww - px * 0.3, d);
}

// ---------- pigmento ----------

void over(inout vec4 acc, vec3 c, float a) {
  a = clamp(a, 0.0, 1.0);
  acc.rgb = acc.rgb * (1.0 - a) + c * a;
  acc.a = acc.a + (1.0 - acc.a) * a;
}

vec3 vivid(vec3 c, float k) {
  float l = dot(c, vec3(0.3, 0.59, 0.11));
  return clamp(mix(vec3(l), c, k), 0.0, 1.0);
}

// Uma lavagem de aquarela a partir de um campo f (positivo dentro).
// Molhada: a borda acumula pigmento (maré), o miolo tem tons, a tinta sangra
// um pouco para fora e mistura com o que já está embaixo.
//  b   campo de refluxo (couve-flor): onde a água voltou, o miolo clareia e
//      ganha uma borda escura própria;
//  wet 0..1, quanto o papel estava molhado ali: a borda se desfaz em névoa;
//  c2  segundo pigmento que sangra dentro do primeiro, na medida de hv.
void glazeW(inout vec4 acc, vec3 c, vec3 c2, float hv, float f, float soft,
            float dens, float gr, float b, float wet) {
  float sw = soft * (1.0 + 7.0 * wet * wet);
  float a = smoothstep(-sw * 0.4 * wet, sw, f);
  float dry = 1.0 - 0.8 * wet;
  float back = smoothstep(0.0, soft * 1.5, b) * smoothstep(soft * 2.0, soft * 7.0, f);
  float brim = back * exp(-max(b, 0.0) / (soft * 2.0));
  float rim = a * exp(-max(f, 0.0) / (soft * 2.4)) * dry;
  float in2 = smoothstep(soft * 5.0, soft * 6.5, f);
  float rim2 = in2 * exp(-max(f - soft * 5.0, 0.0) / (soft * 3.0)) * dry;
  float in3 = smoothstep(soft * 12.0, soft * 14.0, f);
  float rim3 = in3 * exp(-max(f - soft * 12.0, 0.0) / (soft * 3.5));
  float halo = smoothstep(-0.20, 0.02, f) * (1.0 - a);
  // O pigmento não assenta por igual: há poças e claros.
  float pool = 0.72 + 0.66 * hv;
  float al = a * ((0.31 + 0.13 * in2 + 0.10 * in3 - 0.15 * back) * pool +
                  0.60 * rim + 0.26 * rim2 + 0.18 * rim3 + 0.5 * brim) * gr;
  al = clamp(al * dens, 0.0, 0.94) + halo * halo * 0.09 * dens;
  vec3 base = mix(c, c2, smoothstep(0.35, 0.8, hv) * 0.75);
  vec3 cc = mix(base, vivid(base, 1.5) * 1.12 + 0.04, clamp(rim + 0.6 * rim2 + brim, 0.0, 1.0));
  cc = mix(cc, base * 0.82, in3 * 0.35);
  vec3 under = acc.rgb / max(acc.a, 0.001);
  cc = mix(cc, sqrt(cc * under) * 1.06, 0.6 * acc.a);
  over(acc, cc, al);
}

void glazeB(inout vec4 acc, vec3 c, float f, float soft, float dens, float gr, float b) {
  glazeW(acc, c, c, 0.5, f, soft, dens, gr, b, 0.0);
}

void glaze(inout vec4 acc, vec3 c, float f, float soft, float dens, float gr) {
  glazeB(acc, c, f, soft, dens, gr, -1.0);
}

// Campo de uma mancha: ruído deformado menos a distância a um centro.
// fz abre a borda em dedos finos que saem do centro da própria mancha
// (a franja de pena da referência roxa).
float blot(vec2 q, vec2 w, vec2 c, vec2 an, float r0, float fr, vec2 off, float fz) {
  float n = fbm3(q * fr + off + w * 1.9);
  vec2 d = (q - c) * an;
  float l = length(d);
  float a = atan(d.y, d.x);
  float fing = (vn(vec2(a * 9.0, l * 3.0) + off) - 0.5) +
               (vn(vec2(a * 17.0, l * 4.0) + off + 9.0) - 0.5) * 0.22;
  return (n - 0.5) * 1.08 + fing * fz * smoothstep(0.0, r0, l) + (r0 - l) * 0.95;
}

// ---------- papel recortado ----------

void shards(inout vec4 acc, vec2 p, vec2 rad, float sc, float sd, float t, float px,
            float w, vec2 grain) {
  vec2 g = p * sc;
  vec2 id = floor(g);
  vec2 f = fract(g) - 0.5;
  vec2 h = h22(id + sd);
  vec2 h2 = h22(id + sd + 17.3);
  float s = clamp((w * 1.08 - h.x) * 3.0 + 0.35 * sin(t * 0.45 + h.y * 6.28), 0.0, 1.0);
  if (s <= 0.001) return;
  // Apontam mais ou menos para fora do centro, como estilhaços.
  float ang = atan(rad.y, rad.x) + (h.y - 0.5) * 2.2 + step(0.8, h.x) * 3.1416 +
              0.3 * sin(t * 0.27 + h2.x * 6.28);
  vec2 dir = vec2(cos(ang), sin(ang));
  vec2 per = vec2(-dir.y, dir.x);
  float len = 0.46 * s;
  float wd = (0.11 + 0.26 * h2.y) * s;
  float d = sdTri(f, dir * len, -dir * len * 0.62 + per * wd,
                  -dir * len * 0.8 - per * wd * 0.45) / sc;
  float m = smoothstep(px, -px, d);
  // Sombra curta em volta: o caco fica pousado sobre o que está embaixo.
  float vis = smoothstep(0.0, 0.2, s);
  acc.rgb *= 1.0 - 0.5 * vis * smoothstep(0.045, 0.0, d) * (1.0 - m);
  if (m <= 0.001) return;
  vec3 navy = uCd * 0.62;
  vec3 sky = mix(uCd, vec3(0.80, 0.90, 1.0), 0.42);
  vec3 paper = vec3(0.93, 0.90, 0.83);
  float ty = floor(h2.x * 7.0);
  vec2 lf = rot(ang) * f * sc / sc;
  float tn = h21(id + sd + 31.0);
  vec3 teal = vec3(0.14, 0.50, 0.60);
  vec3 c = navy;
  if (ty < 3.5) {
    // azul-marinho liso, com variação de tom entre os cacos e veio de pincel
    c = mix(navy * 0.72, uCd * 0.9, tn * tn);
    c = mix(c, teal, step(0.86, tn) * 0.8);
    c *= 0.85 + 0.3 * fbm2(lf * vec2(4.0, 22.0) + id);
  } else if (ty < 4.5) {
    // bolinhas claras, como as do recorte
    vec2 dg = fract(lf * 11.0) - 0.5;
    float dots = smoothstep(0.22, 0.15, length(dg));
    c = mix(mix(uCd, navy, 0.6), mix(sky, paper, 0.5), dots * 0.9);
  } else if (ty < 5.5) {
    // listras
    float st = smoothstep(0.08, 0.0, abs(fract(lf.y * 13.0 + lf.x * 2.0) - 0.5) - 0.12);
    c = mix(navy * 0.85, sky, st * 0.85);
  } else {
    // papel pintado a pincel
    float br = fbm2(lf * vec2(5.0, 26.0) + id);
    c = mix(uCd * 0.75, sky, br * br * 1.2);
    c = mix(c, vec3(0.16, 0.56, 0.64), smoothstep(0.55, 0.9, vn(id + 3.0)) * 0.6);
  }
  // fibra do papel e fio claro do corte
  c *= 0.86 + 0.28 * vn(grain);
  float edge = smoothstep(-0.006 - 2.0 * px, 0.0, d);
  c = mix(c, paper, edge * 0.38);
  over(acc, c, m * vis * 0.95);
}

// ---------- respingo ----------

float splat(vec2 p, float sc, float sd, float px) {
  vec2 g = p * sc;
  vec2 id = floor(g);
  vec2 f = fract(g);
  vec2 h = h22(id + sd);
  vec2 h2 = h22(id + sd + 9.1);
  float r = (0.02 + 0.3 * pow(h2.x, 7.0)) ;
  vec2 c = 0.3 + 0.4 * h;
  float d = (length(f - c) - r) / sc;
  return smoothstep(px, -px, d) * step(0.35, h2.y);
}

void main() {
  vec2 frag = FlutterFragCoord().xy;
  float m = min(uSize.x, uSize.y);
  float px = 2.0 * uZoom / m;
  vec2 p = (frag - 0.5 * uSize) * px;
  float t = uTime;
  float sd = uSeed;
  vec2 so = vec2(h11(sd + 1.3), h11(sd + 7.7)) * 40.0;
  float s1 = h11(sd + 2.1);
  float s2 = h11(sd + 3.4);
  float s3 = h11(sd + 5.9);

  vec2 q = vec2(abs(p.x), p.y); // dobra de Rorschach
  vec2 a4 = abs(p);             // dobra em quatro (mandala)
  float r = length(p);
  float ang = atan(p.x, -p.y);  // 0 para cima, simétrico em x

  // Cada família respira no seu ritmo, sem nunca sumir de todo.
  // Defasadas em um terço de volta: sempre há uma na frente e as outras ao fundo.
  float th = t * 0.2 + s1 * 6.283;
  float wA = uMix.x * (0.70 + 0.30 * sin(th));
  float wP = uMix.y * (0.52 + 0.48 * sin(th + 2.094));
  float wN = uMix.z * (0.52 + 0.48 * sin(th + 4.189));

  float gAmt = smoothstep(0.014, 0.004, px);
  float gran = 1.0 + gAmt * 0.30 * (vn(p * 170.0 + 7.0) + vn(rot(0.6) * p * 83.0) - 1.0);
  vec2 grain = p * 130.0;

  // Deformação lenta comum a todas as lavagens: é ela que faz a tinta escorrer.
  vec2 w = vec2(fbm(q * 1.25 + so + vec2(0.0, t * 0.045)),
                fbm(q * 1.25 + so + vec2(5.2, 1.7 - t * 0.052))) - 0.5;
  vec2 qw = q + w * 0.10;

  vec4 acc = vec4(0.0);

  // ===== aquarela, estrutura de fora (a mandala amarela) =====
  vec3 ochre = mix(uCa, vec3(0.93, 0.74, 0.25), 0.45);
  vec3 olive = mix(vec3(0.58, 0.63, 0.36), uCa, 0.18);

  float wO = wA * uOrn; // ornamentos da mandala
  if (wO > 0.01) {
    // Faixas ocre em arco, como costelas de asa.
    vec2 bc = vec2(1.95 + 0.1 * sin(t * 0.13), 0.0);
    vec2 bq = a4 + w * 0.06;
    float br = length(bq - bc);
    float bang = atan(bq.y, bc.x - bq.x);
    float k = br * 7.5 - 0.35 * sin(t * 0.19);
    float band = abs(fract(k) - 0.5);
    float bid = floor(k);
    float bw = 0.16 + 0.2 * h11(bid + sd);
    float reach = 0.25 + 0.55 * h11(bid * 1.7 + sd) * (0.6 + 0.4 * sin(t * 0.3 + bid));
    float bm = smoothstep(reach, reach - 0.12, bang) *
               smoothstep(0.62, 0.78, br) * smoothstep(1.62, 1.45, br) *
               smoothstep(0.02, 0.10, bang + 0.05);
    float dry = 0.55 + 0.45 * vn(vec2(br * 60.0, bang * 5.0) + so);
    float bf = (bw - band) * 0.13;
    glaze(acc, ochre, bf, 0.012 + px, wO * bm * dry * 1.35, gran);

    // Banda em lente, oliva, em volta do miolo.
    float lens = sdLens(p + w * 0.05, 0.98 + 0.04 * sin(t * 0.21), 0.56 + 0.05 * sin(t * 0.17 + 1.0));
    float ring = 0.05 + 0.02 * vn(vec2(ang * 3.0, t * 0.1) + so) - abs(lens + 0.04);
    float lw = 0.6 + 0.4 * vn(vec2(ang * 2.0 + 3.0, t * 0.07) + so);
    glaze(acc, olive, ring, 0.014 + px, wO * 1.2 * lw, gran);
  }

  // ===== papel recortado no caleidoscópio (a colagem azul) =====
  if (wP > 0.01) {
    float n = 3.0 + floor(s2 * 2.0); // 6 ou 8 espelhos
    float sA = PI / n;
    // A dobra não gira, para manter o eixo de Rorschach: quem anda é o papel.
    float fa = abs(mod(ang, 2.0 * sA) - sA);
    vec2 kp = vec2(cos(fa), sin(fa)) * r;
    vec2 drift = vec2(t * 0.022, sin(t * 0.05) * 0.4) + so;
    float ringm = smoothstep(0.62, 0.95, r) * (1.0 - 0.75 * smoothstep(1.25, 1.9, r));
    float wp = wP * ringm;
    if (wp > 0.01) {
      shards(acc, rot(0.4) * kp + drift, rot(0.4) * kp, 1.25, sd, t, px, wp, grain);
      shards(acc, rot(-0.7) * kp - drift * 1.3 + 4.7, rot(-0.7) * kp, 1.9, sd + 5.0, t * 1.2, px, wp * 0.95, grain);
      shards(acc, rot(1.9) * kp + drift.yx * 0.8 + 9.1, rot(1.9) * kp, 3.0, sd + 11.0, t * 1.4, px, wp * 0.8, grain);
    }
  }

  // ===== aquarela, o miolo (Rorschach) =====
  float f1 = 0.0;
  float fU = 0.0;
  {
    float grow = 0.88 + 0.12 * wA / max(uMix.x, 0.001);
    float spr = uSpread * 0.04 * sin(r * 9.0 - t * 1.6);
    float soft = 0.013 + px * 1.2;
    float dn = max(uMix.x, 0.0) * (0.72 + 0.28 * wA / max(uMix.x, 0.001));
    // Campo de refluxo, comum: desenha as "couves-flores" dentro das lavagens.
    float bk = fbm3(q * 3.3 + so + 51.0 + w * 2.4 + vec2(0.0, t * 0.03)) - 0.56;

    // asas, abertas para os lados
    float f2 = blot(qw, w, vec2(0.46 + 0.08 * s2, -0.22 - 0.08 * s3 + 0.03 * sin(t * 0.23)),
                    vec2(0.8, 1.35), 0.33 * grow, 2.0, so + 11.0, 0.09) + spr;
    // corpo no eixo
    f1 = blot(qw, w, vec2(0.0, 0.02 + 0.06 * (s1 - 0.5)), vec2(1.35, 0.95 + 0.15 * s2),
              (0.52 + 0.03 * sin(t * 0.31)) * grow, 1.6, so, 0.06) + spr;
    // saia, embaixo
    float f3 = blot(qw, w, vec2(0.24 + 0.08 * s3, 0.42 + 0.06 * s1), vec2(1.0, 1.2),
                    (0.33 + 0.03 * sin(t * 0.27 + 2.0)) * grow, 2.4, so + 23.0, 0.07) + spr;
    // cabeça, em cima
    float f5 = blot(qw, w, vec2(0.0, -0.50 - 0.05 * s1), vec2(1.2, 1.5),
                    (0.20 + 0.02 * sin(t * 0.36)) * grow, 2.8, so + 61.0, 0.05) + spr;
    // coração escuro no eixo
    float f4 = blot(qw, w, vec2(0.10, 0.0), vec2(1.3, 0.9),
                    0.20 + 0.03 * sin(t * 0.4 + 1.0), 3.4, so + 37.0, 0.05);

    fU = max(max(f1, f2), max(f3, f5));
    if (dn > 0.01) {
      // Onde o papel estava molhado e como o pigmento assentou.
      float wet = smoothstep(0.42, 0.78, fbm3(q * 1.7 + so + 77.0 - w * 1.5 + vec2(t * 0.02, 0.0)));
      float hv = fbm3(q * 2.6 + so + 91.0 + w * 2.0 - vec2(0.0, t * 0.025));
      vec3 cHeart = mix(uCb, uCd, 0.6) * 0.9;
      glazeW(acc, uCb, uCc, hv, f2, soft, dn * 1.1, gran, bk, wet);
      glazeW(acc, uCa, uCc, 1.0 - hv, f1, soft, dn * 1.0, gran, bk + 0.06, wet * 0.7);
      glazeW(acc, uCc, uCb, hv, f3, soft, dn * 1.05, gran, -bk - 0.05, 1.0 - wet);
      glazeW(acc, mix(uCa, uCd, 0.55), uCd, hv, f5, soft, dn * 1.1, gran, -1.0, wet * 0.5);
      glazeW(acc, cHeart, uCd * 0.9, 1.0 - hv, f4, soft, dn * 1.25, gran, bk + 0.1, 0.0);

      // Gotas de aquarela em roda do miolo.
      float na = 5.0;
      float aq = abs(ang);
      float ia = floor(aq / PI * na);
      float ca = (ia + 0.5) / na * PI;
      float hr = h11(ia + sd * 3.0);
      float rr = 0.62 + 0.16 * hr + 0.03 * sin(t * 0.5 + ia);
      vec2 dc = vec2(sin(ca), -cos(ca)) * rr;
      float dr = 0.03 + 0.04 * h11(ia + 4.0 + sd) * (0.6 + 0.4 * sin(t * 0.6 + ia * 2.0));
      float fd = dr - length(q - dc) + (vn(q * 30.0 + so) - 0.5) * 0.012;
      glaze(acc, mix(uCc, uCa, hr), fd, 0.007 + px, dn * 1.5, gran);
    }
  }

  // ===== linhas (magenta da mandala, fios do nanquim, teia fractal) =====
  if (wO > 0.01) {
    // Leques de linhas finas e curvas.
    vec2 mc = vec2(0.25, 1.45 + 0.06 * sin(t * 0.2));
    float mr = length(a4 - mc);
    float mk = mr * 26.0;
    float mline = abs(fract(mk) - 0.5) / 26.0;
    float mi = floor(mk);
    float ext = 0.45 + 0.5 * h11(mi + sd) + 0.15 * sin(t * 0.4 + mi);
    float mm = smoothstep(0.78, 0.84, mr) * smoothstep(1.16, 1.10, mr) *
               smoothstep(ext, ext - 0.15, a4.x) * smoothstep(0.30, 0.42, a4.x);
    over(acc, mix(uCb, vec3(0.86, 0.35, 0.80), 0.5), ln(mline, 0.0022, px) * mm * wO * 0.85);

    // Feixe de riscos laranja nas laterais.
    float bk = (a4.x + 0.012 * sin(a4.y * 4.0 + t * 0.3)) * 30.0;
    float bi = floor(bk);
    float bl = abs(fract(bk) - 0.5) / 30.0;
    float blen = (0.2 + 0.5 * h11(bi * 3.1 + sd)) * (0.75 + 0.25 * sin(t * 0.35 + bi));
    float bmask = smoothstep(1.26, 1.30, a4.x) * smoothstep(1.56, 1.52, a4.x) *
                  smoothstep(blen, blen - 0.3, abs(a4.y - 0.55));
    over(acc, mix(uCa, vec3(0.96, 0.52, 0.14), 0.6), ln(bl, 0.0025, px) * bmask * wO * 0.6);

    // Folhas preenchidas de tracinhos.
    vec2 lp = rot(-0.55 + 0.08 * sin(t * 0.3)) * (a4 - vec2(0.70, 0.62));
    float leaf = sdLens(lp, 0.27, 0.085);
    vec2 hp = rot(0.5) * lp;
    float dash = (abs(fract(hp.y * 38.0) - 0.5) - 0.2) / 38.0;
    float gap = smoothstep(0.30, 0.36, abs(fract(hp.x * 13.0 + floor(hp.y * 38.0) * 0.37) - 0.5));
    float lm = smoothstep(px, -px, leaf);
    float dry2 = 0.45 + 0.55 * vn(hp * vec2(40.0, 160.0) + so);
    over(acc, mix(uCa, vec3(0.96, 0.55, 0.18), 0.5),
         lm * smoothstep(0.003 + px, -px, dash) * (1.0 - gap) * dry2 * wO * 0.9);
    glaze(acc, ochre, -leaf, 0.01 + px, wO * 0.5, gran);

    // Pontos espinhosos.
    vec2 sp = a4 - vec2(1.02, 0.24 + 0.02 * sin(t * 0.5));
    float sa = atan(sp.y, sp.x);
    float sr = length(sp);
    float spike = 0.045 + 0.018 * pow(abs(cos(sa * 7.0 + t * 0.2)), 6.0);
    over(acc, olive * 1.15, smoothstep(px, -px, sr - spike) * wO * 0.9);
    over(acc, ochre * 1.1, smoothstep(px, -px, sr - 0.022) * wO);
  }

  {
    // Teia fractal: dobras repetidas (KIFS) que abrem quando o clone pensa.
    vec2 kq = rot(0.37) * a4;
    float kd = 1e3;
    float ks = 1.0;
    mat2 kr = rot(0.72 + 0.10 * sin(t * 0.11) + s1);
    vec2 ko = vec2(0.33 + 0.04 * sin(t * 0.17), 0.20 + 0.05 * cos(t * 0.13));
    for (int i = 0; i < 4; i++) {
      kq = abs(kq) - ko;
      kq = kr * kq;
      kq *= 1.42;
      ks *= 1.42;
      kd = min(kd, abs(kq.y) / ks);
    }
    float reach = 0.42 + 0.95 * uFold + 0.10 * sin(t * 0.25);
    float km = smoothstep(reach, reach * 0.45, r) *
               (0.35 + 0.65 * vn(p * 5.0 + so + t * 0.05));
    float kw = clamp(0.10 + 0.45 * wN * (0.4 + 0.6 * uEnergy) + uFold, 0.0, 1.0);
    over(acc, mix(INK, uCc, 0.35), ln(kd, 0.0016 + 0.001 * uFold, px) * km * kw * 0.8);
    // Aprendendo: marés finas que saem do centro, como tinta abrindo na água.
    if (uSpread > 0.01) {
      float rw = r + 0.03 * (fbm2(q * 3.0 + so) - 0.5) * 2.0;
      float rk = rw * 3.2 - t * 0.35;
      float rl = abs(fract(rk) - 0.5) / 3.2;
      float rf = smoothstep(1.25, 0.3, r) * smoothstep(0.1, 0.3, r);
      over(acc, mix(INK, uCa, 0.5), ln(rl, 0.003, px) * rf * uSpread * 0.55);
    }
  }

  // ===== nanquim (o preto e branco de linhas; no preto, o nanquim é claro) =====
  if (wN > 0.01) {
    // Raios finos.
    float nk = 56.0;
    float aa = abs(ang);
    float ri = floor(aa / PI * nk);
    float rc = (ri + 0.5) / nk * PI;
    float rh = h11(ri * 1.3 + sd);
    float rd = r * abs(sin(aa - rc));
    float r1 = 0.15 + 0.5 * h11(ri + 9.0 + sd);
    float r2 = r1 + (0.25 + 1.1 * rh) * (0.55 + 0.45 * sin(t * 0.33 + ri * 1.7));
    float rm = step(0.68, rh) * smoothstep(r1, r1 + 0.05, r) * smoothstep(r2, r2 - 0.08, r);
    over(acc, INK, ln(rd, 0.0013, px) * rm * wN * 0.6);

    // Laços longos e finos (elipses) nas diagonais.
    for (int i = 0; i < 3; i++) {
      float fi = float(i);
      float la = 0.55 + 0.42 * fi + 0.12 * sin(t * 0.21 + fi * 2.0) + s3;
      vec2 ep = rot(la) * a4;
      vec2 ab = vec2(0.62 + 0.14 * fi, 0.10 + 0.05 * sin(t * 0.3 + fi * 1.3));
      vec2 ec = vec2(0.72 + 0.1 * fi, 0.0);
      float ed = abs(length((ep - ec) / ab) - 1.0) * ab.y;
      over(acc, INK, ln(ed, 0.0013, px) * wN * 0.55);
    }

    // Pirulitos: haste que cresce e gota na ponta.
    float pn = 9.0;
    float pi2 = floor(aa / PI * pn);
    float pc = (pi2 + 0.5) / pn * PI;
    float ph = h11(pi2 * 2.3 + sd + 4.0);
    vec2 pd = vec2(sin(pc), -cos(pc));
    float cyc = 0.5 + 0.5 * sin(t * 0.37 + pi2 * 1.9 + ph * 6.0);
    float pr1 = 0.50 + 0.2 * ph;
    float pr2 = pr1 + (0.10 + 0.22 * h11(pi2 + sd)) * (0.35 + 0.65 * cyc);
    vec2 pq = vec2(abs(p.x), p.y);
    float stem = sdSeg(pq, pd * pr1, pd * pr2) - 0.006;
    float drop = length(pq - pd * (pr2 + 0.02)) - (0.022 + 0.035 * ph) * (0.5 + 0.5 * cyc);
    float lol = smin(stem, drop, 0.02);
    over(acc, INK, smoothstep(px, -px, lol) * wN * step(0.3, ph) * 0.95);

    // Manchas redondas que se fundem (metabolas), em quatro: nanquim aguado,
    // com borda carregada e miolo em tons, como a mancha cinza.
    float gk = 0.55 + 0.45 * wN / max(uMix.z, 0.001);
    vec2 b1 = vec2(0.20 + 0.03 * sin(t * 0.3), 0.19 + 0.03 * cos(t * 0.23));
    vec2 b2 = vec2(0.30 + 0.04 * sin(t * 0.21 + 1.0), 0.30 + 0.04 * sin(t * 0.33));
    vec2 b3 = vec2(0.11 + 0.02 * sin(t * 0.4), 0.07);
    vec2 b4 = vec2(0.86 + 0.04 * sin(t * 0.19), 0.05 + 0.03 * sin(t * 0.5));
    vec2 bw2 = a4 + w * 0.09;
    float bd = length(bw2 - b1) - 0.058 * gk;
    bd = smin(bd, length(bw2 - b2) - 0.04 * gk, 0.05);
    bd = smin(bd, length(bw2 - b3) - 0.03 * gk, 0.06);
    bd = min(bd, length(bw2 - b4) - 0.03 * gk);
    bd = min(bd, length(bw2 - b4 - vec2(0.0, 0.085)) - 0.022 * gk);
    bd += (vn(a4 * 14.0 + so) - 0.5) * 0.022;
    float bm = smoothstep(0.004 + px, -px, bd);
    float tone = 0.78 + 0.22 * fbm2(a4 * 9.0 + so + t * 0.05);
    float brim = exp(-max(-bd, 0.0) / 0.012);
    over(acc, INK * mix(tone, 1.0, brim), bm * min(uMix.z, 1.0) * (0.25 + 0.75 * gk) * (0.78 + 0.16 * brim) * gran);
  }

  // ===== respingo (de todas as referências) =====
  {
    float fall = smoothstep(1.9, 0.5, r) * smoothstep(0.15, 0.5, r);
    float cloud = smoothstep(0.42, 0.7, fbm2(q * 1.8 + so + t * 0.03));
    float sp1 = splat(q + w * 0.08, 9.0, sd, px);
    float sp2 = splat(q - w * 0.05 + 3.0, 21.0, sd + 2.0, px);
    float tw = 0.5 + 0.5 * sin(t * 0.8 + h21(floor(q * 9.0)) * 6.28);
    over(acc, mix(uCa, uCb, h21(floor((q + w * 0.08) * 9.0))) * 1.1,
         sp1 * fall * cloud * (0.4 + 0.6 * tw) * max(wA, 0.3 * uMix.x) * 0.9);
    over(acc, INK, sp2 * fall * (0.3 + 0.7 * cloud) * (0.25 + 0.75 * max(wN, 0.4 * uMix.z)) * 0.7);
  }

  // Sem treino: só o contorno do corpo, em fio branco.
  if (uGhost > 0.001) {
    float gl = ln(abs(fU) / 1.2, 0.006, px);
    vec4 gh = vec4(INK, 1.0) * min(gl * 0.9 + 0.045 * smoothstep(0.0, 0.05, fU), 1.0);
    acc = mix(acc, gh, uGhost);
  }

  float disc = mix(1.0, smoothstep(1.0, 0.72, length(frag - 0.5 * uSize) / (0.5 * m)), uDisc);
  fragColor = acc * uAlpha * disc;
}
