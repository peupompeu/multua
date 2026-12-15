#version 460 core
#include <flutter/runtime_effect.glsl>

// Tinta viva do Multua: uma pintura que nunca para.
//
// Cada elemento das referências é uma camada própria, todas dobradas no mesmo
// eixo (Rorschach) e convivendo no mesmo papel:
//   aguadas    manchas de aquarela translúcidas, com borda escura e sangria
//   anel       a amêndoa verde da mandala amarela
//   faixas     pinceladas paralelas em arco
//   hachura    folha de tracinhos
//   recortes   triângulos e luas de papel pintado (a azul geométrica)
//   gotas      pingos com borda seca; no nanquim viram borrões com haste
//   linhas     fios finos em laço e riscos retos (a de nanquim)
//   respingos  pontinhos espalhados
// Quatro humores (rosa e azul, amarela, azul, nanquim) se revezam devagar e
// nenhum some por completo: muda o peso de cada camada e a cor dos pigmentos.

precision highp float;

uniform vec2 uSize;
uniform float uTime;
uniform float uSeed; // 0 a 100, própria de cada pessoa
uniform float uEnergy; // 0 parado, 1 pensando
uniform vec4 uMood; // pesos (rosa, amarela, azul, nanquim); x < 0 = automático
uniform float uPaper; // 1 papel claro, 0 tinta luminosa sobre fundo escuro
uniform float uInk; // 0 só os fios (clone sem treino), 1 pintura inteira
uniform float uSplash; // respingos extras (aprendendo)
uniform float uBleed; // 1 ocupa a tela toda, 0 some antes da borda

out vec4 fragColor;

// --- corpo ---
const float TAU = 6.2831853;

float h11(float n) {
  n = fract(n * .1031);
  n *= n + 33.33;
  n *= n + n;
  return fract(n);
}

float h21(vec2 p) {
  vec3 p3 = fract(vec3(p.xyx) * .1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}

vec2 h22(vec2 p) {
  vec3 p3 = fract(vec3(p.xyx) * vec3(.1031, .1030, .0973));
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.xx + p3.yz) * p3.zy);
}

float h31(vec3 p3) {
  p3 = fract(p3 * .1031);
  p3 += dot(p3, p3.zyx + 31.32);
  return fract((p3.x + p3.y) * p3.z);
}

float vn(vec3 p) {
  vec3 i = floor(p);
  vec3 f = fract(p);
  f = f * f * (3. - 2. * f);
  float a = mix(h31(i), h31(i + vec3(1., 0., 0.)), f.x);
  float b = mix(h31(i + vec3(0., 1., 0.)), h31(i + vec3(1., 1., 0.)), f.x);
  float c = mix(h31(i + vec3(0., 0., 1.)), h31(i + vec3(1., 0., 1.)), f.x);
  float d = mix(h31(i + vec3(0., 1., 1.)), h31(i + vec3(1., 1., 1.)), f.x);
  return mix(mix(a, b, f.y), mix(c, d, f.y), f.z);
}

float fbm(vec3 p) {
  float a = .5;
  float s = 0.;
  for (int i = 0; i < 4; i++) {
    s += a * vn(p);
    p = p * 2.03 + vec3(11.7, 5.3, 2.1);
    a *= .5;
  }
  return s / .9375;
}

float fbm2(vec3 p) {
  return (vn(p) * 2. + vn(p * 2.03 + vec3(11.7, 5.3, 2.1))) / 3.;
}

mat2 rot(float a) {
  float c = cos(a);
  float s = sin(a);
  return mat2(c, -s, s, c);
}

float sdSeg(vec2 p, vec2 a, vec2 b) {
  vec2 pa = p - a;
  vec2 ba = b - a;
  return length(pa - ba * clamp(dot(pa, ba) / dot(ba, ba), 0., 1.));
}

// Triângulo isósceles com a ponta na origem e a base em y = q.y.
float sdTri(vec2 p, vec2 q) {
  p.x = abs(p.x);
  vec2 a = p - q * clamp(dot(p, q) / dot(q, q), 0., 1.);
  vec2 b = p - q * vec2(clamp(p.x / q.x, 0., 1.), 1.);
  float s = -sign(q.y);
  vec2 d = min(vec2(dot(a, a), s * (p.x * q.y - p.y * q.x)),
               vec2(dot(b, b), s * (p.y - q.y)));
  return -sqrt(d.x) * sign(d.y);
}

float pulse(float x) {
  float c = .5 + .5 * cos(TAU * x);
  return .1 + .9 * smoothstep(.35, .95, c);
}

// Pigmento translúcido: quanto mais denso, mais a luz do papel toma a cor.
vec3 glaze(vec3 col, vec3 pig, float d) {
  return col * exp(-d * (1. - pig) * 1.7);
}

void main() {
  vec2 fc = FlutterFragCoord().xy;
  float mn = min(uSize.x, uSize.y);
  vec2 p = (fc - .5 * uSize) / (.5 * mn);
  float px = 2. / mn;
  // No disco de papel a pintura fica com margem; sangrando, usa tudo.
  vec2 pd = p;
  float zoom = mix(1.13, 1., uBleed);
  p *= zoom;
  px *= zoom;
  float t = uTime;
  float sd = uSeed;
  float en = clamp(uEnergy, 0., 1.);

  vec2 q = vec2(abs(p.x), p.y); // dobra de Rorschach
  vec2 s = abs(p); // dobra dupla (mandala)

  // Humores.
  vec4 m = uMood;
  if (m.x < 0.) {
    float ph = t / 46. + h11(sd + 3.) ;
    m = vec4(pulse(ph), pulse(ph - .25), pulse(ph - .5), pulse(ph - .75));
  }
  float msum = m.x + m.y + m.z + m.w;
  vec4 mw = m / msum;
  float ink = clamp(uInk, 0., 1.);

  float tz = t * (.035 + .10 * en);
  float edge = mix(1. - smoothstep(.80, .95, length(p)), 1., uBleed);

  // Papel.
  float grain = vn(vec3(fc * .9, 3.)) - .5;
  float fiber = vn(vec3(fc.x * .08, fc.y * 1.1, 7.)) - .5;
  vec3 paper = vec3(.962, .952, .925) * (1. + grain * .035 + fiber * .02);
  vec3 col = paper;
  float pgran = .82 + .36 * vn(vec3(fc * .45, 11.));

  // --- Aguadas -------------------------------------------------------------
  // Com o humor rosa a mancha perde a dobra de cima e de baixo e vira o
  // Rorschach clássico; nos outros é mandala.
  float asym = clamp(mw.x * 2.2 - .15, 0., 1.);
  vec2 wob = vec2(vn(vec3(q * 1.4 + sd, tz * .6)),
                  vn(vec3(q * 1.4 + sd + 31., tz * .6))) - .5;
  vec2 wq = s + asym * (wob * 1.2 + vec2(0., .22 * p.y));
  vec2 wv = vec2(fbm(vec3(wq * 1.5 + sd, tz)),
                 fbm(vec3(wq * 1.5 + sd + 47., tz + 9.))) - .5;

  vec3 w0 = mw.x * vec3(.93, .27, .50) + mw.y * vec3(.97, .76, .20) +
            mw.z * vec3(.42, .62, .86) + mw.w * vec3(.30, .30, .33);
  vec3 w1 = mw.x * vec3(.15, .24, .72) + mw.y * vec3(.93, .47, .13) +
            mw.z * vec3(.12, .40, .58) + mw.w * vec3(.16, .16, .18);
  vec3 w2 = mw.x * vec3(.56, .22, .74) + mw.y * vec3(.50, .56, .28) +
            mw.z * vec3(.10, .16, .50) + mw.w * vec3(.05, .05, .06);
  float washAmt = (m.x * 1. + m.y * .8 + m.z * .42 + m.w * .5) * ink;
  washAmt = clamp(washAmt, 0., 1.15);

  for (int j = 0; j < 3; j++) {
    float fj = float(j);
    vec3 pig = j == 0 ? w0 : (j == 1 ? w1 : w2);
    float sc = 1.15 + .5 * fj;
    vec2 off = vec2(13. * fj + sd * 1.7, 7. * fj + sd * .6);
    float f = fbm(vec3((wq + wv * 1.15) * sc + off, tz * 1.3 + 5. * fj));
    // Cada aguada mora num canto: uma nas asas, uma no miolo, uma embaixo.
    vec2 cj = j == 0 ? vec2(.36, .26) : (j == 1 ? vec2(.0, .0) : vec2(.20, .48));
    cj += .08 * vec2(sin(t * .05 + fj * 2. + sd), cos(t * .04 + fj + sd));
    float r = length((wq - cj) * vec2(1., 1.12));
    float env = 1. - smoothstep(.05, .78 - .06 * fj, r);
    env *= 1. - smoothstep(.72, .98, length(wq));
    float f2 = f * 1.05 + env * .30 - .12 * smoothstep(.6, 1., length(wq)) -
               .6 * smoothstep(.62, .92, length(p));
    float th = mix(.98, .70, washAmt) + .02 * fj;
    float sf = vn(vec3(q * 2.6 + fj * 9. + sd, tz));
    float soft = mix(.006, .10, sf * sf);
    float mask = smoothstep(th, th + soft, f2);
    float rim = mask * (1. - smoothstep(th + soft, th + soft + .03, f2));
    float inner = .35 + .65 * vn(vec3(wq * 3.6 + off, tz * 2.));
    // Franja de borda, como pigmento que correu no papel molhado.
    float frill = vn(vec3(wq * 34. + off, tz)) * rim;
    float d = (mask * inner * .62 + rim * .50 + frill * .45) * pgran;
    col = glaze(col, pig, d * edge * (.55 + .45 * washAmt) * smoothstep(0., .12, washAmt));
  }

  // --- Amêndoa (anel largo da amarela) --------------------------------------
  {
    float wobr = (fbm2(vec3(s * 2.2 + sd, tz)) - .5) * .10;
    float er = length(vec2(p.x, abs(p.y) + .52)) + wobr;
    float R0 = 1.0 + .035 * sin(t * .21 + sd);
    float dd = abs(er - R0);
    float band = smoothstep(.062, .05, dd);
    float brim = band - smoothstep(.05, .034, dd);
    float tex = .45 + .55 * vn(vec3(s * 5. + sd, tz * 2.));
    col = glaze(col, vec3(.47, .53, .27),
                (band * tex * .55 + brim * .45) * m.y * ink * edge * pgran);
  }

  // --- Faixas (pinceladas paralelas) ---------------------------------------
  {
    vec2 v = s - vec2(1.34, -.18);
    float rho = length(v);
    float th = atan(v.y, -v.x);
    float bend = 2.4 * fbm2(vec3(s * 1.4 + sd, tz));
    float bands = smoothstep(.15, .55, sin(rho * 44. - t * .25 + bend));
    float reg = smoothstep(.02, .18, th) * smoothstep(1.25, .75, th) *
                smoothstep(.42, .52, rho) * smoothstep(1.12, .96, rho);
    reg *= smoothstep(.30, .55, vn(vec3(rho * 3., th * 2.5 + sd, tz)));
    float dry = .45 + .55 * vn(vec3(rho * 70., th * 5., 1.));
    col = glaze(col, vec3(.96, .72, .16),
                bands * reg * dry * (m.y * 1.5 + m.x * .12) * ink * edge);
  }

  // --- Hachura (folha de tracinhos) ----------------------------------------
  {
    vec2 lc = vec2(.50, .56) + .05 * vec2(sin(t * .13 + sd), cos(t * .17));
    vec2 u = rot(-.55 + .22 * sin(t * .09 + sd)) * (s - lc);
    float leaf = length(vec2(u.x, abs(u.y) + .30)) - .40;
    float inside = smoothstep(.0, -.02, leaf);
    float row = floor(u.y * 30.);
    float ry = abs(fract(u.y * 30.) - .5);
    float seg = fract(u.x * 8. + row * .37 + t * .03 * (mod(row, 2.) * 2. - 1.));
    float dash = smoothstep(.30, .18, ry) * smoothstep(.0, .06, seg) *
                 smoothstep(.72, .62, seg);
    col = glaze(col, vec3(.92, .40, .10),
                dash * inside * (m.y * .95 + m.z * .2) * ink * edge * pgran);
  }

  // --- Recortes (a azul geométrica) ----------------------------------------
  for (int i = 0; i < 9; i++) {
    float fi = float(i);
    vec2 hi = h22(vec2(fi * 7.3 + 1., sd));
    float hk = h11(fi * 3.1 + sd);
    float ap = smoothstep(fi * .075, fi * .075 + .30, m.z) * ink * edge;
    vec2 c = vec2(.08 + .58 * hi.x, .06 + .58 * hi.y) +
             .12 * vec2(sin(t * .11 + fi * 2.1), cos(t * .09 + fi * 1.3));
    float dir = mod(fi, 2.) * 2. - 1.;
    float ang = hi.x * TAU + dir * t * (.04 + .05 * hi.y) * (1. + en);
    float sz = (.07 + .22 * hk * hk) * (.55 + .45 * ap);
    vec2 tq = vec2(sz * (.22 + .55 * hi.y), sz * 2.3);
    vec2 u = rot(ang) * (s - c);
    vec2 us = rot(ang) * (s - c - vec2(.014, .018));
    float d;
    float ds;
    if (i < 7) {
      d = sdTri(u + vec2(0., tq.y * .5), tq);
      ds = sdTri(us + vec2(0., tq.y * .5), tq);
    } else {
      // Lua: disco menos disco.
      float rr = sz * 1.1;
      d = max(length(u) - rr, rr * .92 - length(u - vec2(rr * .45, 0.)));
      ds = max(length(us) - rr, rr * .92 - length(us - vec2(rr * .45, 0.)));
    }
    // Sombra do papel recortado.
    col *= 1. - .34 * ap * smoothstep(.022, -.004, ds);
    vec3 sc = hk < .30 ? vec3(.07, .11, .34)
            : (hk < .58 ? vec3(.12, .30, .70)
            : (hk < .80 ? vec3(.10, .42, .56) : vec3(.44, .66, .87)));
    float kind = h11(fi * 5.7 + sd + 2.);
    float pat = 0.;
    if (kind > .66) {
      vec2 g = fract(u * 30.) - .5;
      pat = smoothstep(.30, .22, length(g));
    } else if (kind > .36) {
      pat = smoothstep(.30, .20, abs(fract(u.y * 26. + u.x * 6.) - .5));
    }
    sc = mix(sc, vec3(.80, .88, .96), pat * .78);
    sc *= .80 + .34 * vn(vec3(u * 9., fi)); // tinta irregular no recorte
    float a = smoothstep(px, -px, d) * ap;
    col = mix(col, sc * (.97 + grain * .2), a * .96);
  }

  // --- Gotas ---------------------------------------------------------------
  {
    float G = 3.4;
    vec2 gp = s * G;
    vec2 base = floor(gp);
    float kshare = mw.w;
    vec3 dpig = mw.x * vec3(.80, .16, .42) + mw.y * vec3(.90, .42, .10) +
                mw.z * vec3(.10, .22, .55) + mw.w * vec3(.02, .02, .03);
    float dens = (.30 + .30 * m.y + .38 * m.w + .30 * uSplash) * ink;
    for (int oy = -1; oy <= 1; oy++) {
      for (int ox = -1; ox <= 1; ox++) {
        vec2 id = base + vec2(float(ox), float(oy));
        vec2 r0 = h22(id + sd);
        float lt = t * (.045 + .05 * r0.x) * (1. + 1.5 * en) + r0.y * 10.;
        float k = floor(lt);
        float ph = fract(lt);
        vec2 r1 = h22(id + k * 17.3 + sd);
        if (h21(id * 1.7 + k + sd) > dens) continue;
        vec2 c = id + .18 + .64 * r1;
        float rad = (.05 + .36 * r1.x * r1.x * r1.y + .12 * kshare) *
                    smoothstep(0., .18, ph);
        float life = 1. - smoothstep(.78, 1., ph);
        vec2 dv = gp - c;
        float wob = (vn(vec3(dv * 7. / max(rad, .05) * .2 + id, k)) - .5) * .35;
        float dd = length(dv) - rad * (1. + wob);
        float pw = px * G;
        float disc = smoothstep(pw, -pw, dd);
        float rim = disc * smoothstep(-rad * .28, 0., dd);
        float body = mix(.30 + .35 * vn(vec3(gp * 5., k)), 1., kshare);
        float dn = (disc * body + rim * .7) * mix(1.1, 5., kshare);
        // Haste do borrão de nanquim.
        vec2 dir = normalize(r1 - .5 + vec2(.001, 0.));
        float st = sdSeg(gp, c, c + dir * rad * (2.5 + 3. * r0.x));
        dn += smoothstep(pw * 1.6, pw * .4, st) * 4. *
              smoothstep(.25, .6, kshare);
        float er = clamp(length(c / G), 0., 1.2);
        col = glaze(col, dpig, dn * life * edge * smoothstep(1.05, .8, er));
      }
    }
  }

  // --- Fios ----------------------------------------------------------------
  float lineW = max(max(m.y * .75, m.w), max(m.z * .35, m.x * .3));
  lineW = mix(1., lineW, ink);
  vec3 linePig = mw.x * vec3(.35, .12, .45) + mw.y * vec3(.55, .16, .55) +
                 mw.z * vec3(.08, .12, .38) + mw.w * vec3(.03, .03, .04);
  linePig = mix(vec3(.25), linePig, ink);
  float lines = 0.;
  {
    // Curvas de nível de um campo suave: laços finos que mudam sem parar.
    vec3 gp = vec3(s * 1.7 + sd * .3 + 40., t * (.018 + .03 * en));
    float e = .012;
    float g0 = vn(gp);
    float gx = vn(gp + vec3(e, 0., 0.)) - g0;
    float gy = vn(gp + vec3(0., e, 0.)) - g0;
    float gl = length(vec2(gx, gy)) / e * 1.7;
    float N = 9.;
    float dl = abs(fract(g0 * N) - .5) / (N * max(gl, .05));
    float reg = smoothstep(.42, .62, vn(vec3(s * 1.3 + 70. + sd, t * .025)));
    reg = max(reg, 1. - ink);
    lines += smoothstep(1.3 * px, .35 * px, dl) * reg;
    // Círculos finos.
    float rr = length(p);
    lines += smoothstep(1.2 * px, .3 * px, abs(rr - .86 - .02 * sin(t * .3))) * .45;
    lines += smoothstep(1.2 * px, .3 * px, abs(rr - .58 + .03 * sin(t * .17 + 2.))) * .3;
  }
  {
    // Riscos retos, dobrados também na diagonal (a de nanquim).
    vec2 sk = s.y > s.x ? s.yx : s;
    float kw = max(smoothstep(.2, .7, m.w), 1. - ink) ;
    for (int i = 0; i < 5; i++) {
      float fi = float(i);
      vec2 a = h22(vec2(fi + 11., sd)) * vec2(.35, .3) +
               .06 * vec2(sin(t * .07 + fi), cos(t * .05 + fi * 2.));
      vec2 b = vec2(.55, .1) + h22(vec2(fi + 23., sd)) * vec2(.45, .75) +
               .10 * vec2(sin(t * .06 + fi * 3.), cos(t * .08 + fi));
      lines += smoothstep(1.1 * px, .3 * px, sdSeg(sk, a, b)) * kw * .8;
    }
  }
  col = mix(col, linePig, clamp(lines, 0., 1.) * lineW * edge * .85);

  // --- Respingos -----------------------------------------------------------
  {
    float G = 24.;
    vec2 gp = s * G;
    vec2 id = floor(gp);
    float k = floor(t * .04 + h21(id + sd) * 9.);
    vec2 r = h22(id + sd + k * 3.7);
    float clump = vn(vec3(s * 3.1 + sd, t * .02));
    float dens = (.05 + .30 * m.w + .14 * m.y + .5 * uSplash) * ink *
                 smoothstep(.30, .75, clump) * smoothstep(.05, .3, length(p));
    float rad = .03 + .17 * r.x * r.x * r.x;
    float dd = length(gp - (id + .18 + .64 * r)) - rad;
    float dot_ = smoothstep(px * G, -px * G, dd) * step(h21(id * 2.3 + sd + k), dens);
    float fall = smoothstep(1.15, .35, length(p)) ;
    col = glaze(col, linePig, dot_ * 2.2 * fall * edge);
  }

  // --- Saída ---------------------------------------------------------------
  // Papel: a pintura como ela é. Escuro: o pigmento vira luz, o nanquim vira
  // tinta branca, e o fundo fica transparente.
  vec3 rel = clamp(col / paper, 0., 1.);
  float mx = max(rel.r, max(rel.g, rel.b));
  float mi = min(rel.r, min(rel.g, rel.b));
  float a = pow(1. - mi, .85);
  float sat = (mx - mi) / max(mx, .001);
  vec3 tint = mix(vec3(1.), rel / max(mx, .001), clamp(sat * 2.4, 0., 1.));
  tint = mix(tint, vec3(1.), .08);
  vec4 dark = vec4(tint * a, a);
  // Sem sangrar, o papel é um disco de borda rasgada.
  float deckle = (vn(vec3(pd * 9., 5.)) - .5) * .018 +
                 (vn(vec3(pd * 40., 6.)) - .5) * .006;
  float pa = mix(smoothstep(.992, .992 - 2.5 * px, length(pd) + deckle), 1., uBleed);
  vec4 light = vec4(col * pa, pa);
  fragColor = mix(dark, light, uPaper);
}
