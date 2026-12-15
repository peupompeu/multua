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
// Quatro humores (rosa e azul, amarela, azul, nanquim) se revezam devagar:
// um de cada vez, e na passagem o que sai se desfaz enquanto o outro nasce.
// Cada camada tem lugar fixo na composição, para somar em vez de competir.

precision highp float;

uniform vec2 uSize;
uniform float uTime;
uniform float uSeed; // 0 a 100, própria de cada pessoa
uniform float uEnergy; // 0 parado, 1 pensando
uniform vec4 uMood; // pesos (rosa, amarela, azul, nanquim); x < 0 = automático
uniform float uPaper; // 1 papel claro, 0 tinta luminosa sobre fundo escuro
uniform float uInk; // 0 só os fios (clone sem treino), 1 pintura inteira
uniform float uSplash; // respingos extras (aprendendo)
uniform float uHue; // gira a cor da aura (radianos)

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

// Peso de um humor ao longo do ciclo: fica cheio um tempo, some antes do
// seguinte encher. Na troca os dois estão pela metade, nunca os quatro juntos.
float pulse(float x) {
  float d = abs(fract(x + .5) - .5);
  return 1. - smoothstep(.065, .165, d);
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
  vec2 pd = p;
  // A área pode ter qualquer proporção: A é meio lado em cada eixo.
  vec2 A = uSize / mn;
  float t = uTime;
  float sd = uSeed;
  float en = clamp(uEnergy, 0., 1.);

  vec2 q = vec2(abs(p.x), p.y); // dobra de Rorschach
  vec2 s = abs(p); // dobra dupla (mandala)
  // Distância até a borda da área (0 no centro, 1 na borda), com contorno
  // irregular que muda devagar: a tinta ocupa a forma que derem a ela, sem
  // virar círculo nem bater em borda reta.
  vec2 pn = p / A;
  vec2 p2 = pn * pn;
  float shape = (vn(vec3(s * 1.7 + uSeed, uTime * .03)) - .5) * .26;
  float rr = sqrt(sqrt(p2.x * p2.x + p2.y * p2.y)) + shape;
  // Tremor de mão: nada é régua, todo traço sai um pouco torto.
  vec2 hj = (vec2(vn(vec3(s * 4.5, sd)), vn(vec3(s * 4.5 + 9., sd + 4.))) - .5) * .05;
  vec2 sh = s + hj;
  float rh = length(sh);

  // Humores.
  vec4 m = uMood;
  if (m.x < 0.) {
    float ph = t / 52. + h11(sd + 3.);
    m = vec4(pulse(ph), pulse(ph - .25), pulse(ph - .5), pulse(ph - .75));
  }
  float msum = max(m.x + m.y + m.z + m.w, .001);
  vec4 mw = m / msum;
  float ink = clamp(uInk, 0., 1.);

  float tz = t * (.035 + .10 * en);
  float edge = 1. - smoothstep(.86, 1.0, rr - shape * .6);

  // Papel.
  float grain = vn(vec3(fc * .9, 3.)) - .5;
  float fiber = vn(vec3(fc.x * .08, fc.y * 1.1, 7.)) - .5;
  vec3 paper = vec3(.962, .952, .925) * (1. + grain * .035 + fiber * .02);
  vec3 col = paper;
  float pgran = .82 + .36 * vn(vec3(fc * .45, 11.));

  // A pintura tem um esqueleto fixo, e cada elemento tem o seu lugar nele:
  // o miolo é das aguadas, a faixa do meio é dos recortes e das gotas, a
  // moldura é da amêndoa, das faixas e dos fios. Assim nada briga por espaço.

  // --- Aguadas (miolo) -----------------------------------------------------
  // Com o humor rosa a mancha perde a dobra de cima e de baixo e vira o
  // Rorschach clássico, maior; nos outros é o coração da mandala.
  float asym = clamp(mw.x * 1.6 - .2, 0., 1.);
  vec2 wob = vec2(vn(vec3(q * 1.4 + sd, tz * .6)),
                  vn(vec3(q * 1.4 + sd + 31., tz * .6))) - .5;
  vec2 wq = s + asym * (wob * 1.2 + vec2(0., .22 * p.y));
  vec2 wv = vec2(fbm(vec3(wq * 1.5 + sd, tz)),
                 fbm(vec3(wq * 1.5 + sd + 47., tz + 9.))) - .5;

  vec3 w0 = mw.x * vec3(.93, .30, .52) + mw.y * vec3(.97, .78, .22) +
            mw.z * vec3(.50, .68, .90) + mw.w * vec3(.36, .36, .39);
  vec3 w1 = mw.x * vec3(.17, .26, .72) + mw.y * vec3(.94, .50, .14) +
            mw.z * vec3(.16, .40, .66) + mw.w * vec3(.14, .14, .16);
  vec3 w2 = mw.x * vec3(.58, .26, .74) + mw.y * vec3(.86, .34, .12) +
            mw.z * vec3(.10, .18, .50) + mw.w * vec3(.05, .05, .06);
  float washAmt = clamp((m.x * 1. + m.y * .92 + m.z * .46 + m.w * .56) * ink,
                        0., 1.);
  float reach = mix(.66 + .10 * mw.y, .94, asym); // até onde a aguada vai
  float echo = 0.;

  for (int j = 0; j < 3; j++) {
    float fj = float(j);
    vec3 pig = j == 0 ? w0 : (j == 1 ? w1 : w2);
    float sc = 1.15 + .5 * fj;
    vec2 off = vec2(13. * fj + sd * 1.7, 7. * fj + sd * .6);
    vec2 wp = (wq + wv * 1.15) * sc + off;
    float tzz = tz * 1.3 + 5. * fj;
    float f = fbm(vec3(wp, tzz));
    vec2 cj = j == 0 ? vec2(.26, .20) : (j == 1 ? vec2(.0, .0) : vec2(.12, .34));
    cj = cj * (.7 + .6 * asym) +
         .06 * vec2(sin(t * .05 + fj * 2. + sd), cos(t * .04 + fj + sd));
    float r = length((wq - cj * A) / A * vec2(1., 1.06));
    float env = 1. - smoothstep(.05, reach * (.9 - .08 * fj), r);
    float f2 = f * 1.05 + env * .30 - .7 * smoothstep(reach - .22, reach + .06, rr);
    float th = mix(.98, .71, washAmt) + .025 * fj;
    float sf = vn(vec3(q * 2.6 + fj * 9. + sd, tz));
    float soft = mix(.006, .10, sf * sf);
    float mask = smoothstep(th, th + soft, f2);
    float rim = mask * (1. - smoothstep(th + soft, th + soft + .03, f2));
    float inner = .30 + .70 * vn(vec3(wq * 3.6 + off, tz * 2.));
    float frill = vn(vec3(wq * 34. + off, tz)) * rim;
    float wgt = j == 2 ? .55 : 1.;
    float d = (mask * inner * .52 + rim * .50 + frill * .40) * pgran * wgt;
    col = glaze(col, pig,
                d * edge * (.55 + .45 * washAmt) * smoothstep(0., .12, washAmt));

    if (j == 1) {
      // Eco: dois ou três fios que contornam a mancha por fora, como curvas
      // de nível. São do mesmo campo da aguada, então sempre combinam com ela.
      float e = .02;
      float fx = fbm(vec3(wp + vec2(e * sc, 0.), tzz));
      float fy = fbm(vec3(wp + vec2(0., e * sc), tzz));
      float gl = length(vec2(fx - f, fy - f)) / e * 1.05;
      float dl = .034;
      float v = (th - f2) / dl;
      float dist = abs(fract(v - .5) - .5) * dl / max(gl, .25);
      float band = smoothstep(.45, .6, v) * smoothstep(3.55, 3.4, v);
      echo = smoothstep(1.25 * px, .3 * px, dist) * band;
    }
  }

  // --- Amêndoa, faixas e arcos (a amarela) ---------------------------------
  // Tudo aqui é a mesma pincelada repetida: a amêndoa larga, as faixas
  // paralelas por fora e os arcos finos por dentro seguem a mesma curva. Cada
  // traço nasce no alto e corre até as pontas, como pincel de verdade.
  if (m.y > .01) {
    float low = fbm2(vec3(s * 1.6 + sd, tz));
    vec2 sa = sh / A;
    float er = length(vec2(sa.x, sa.y + .50)) + (low - .5) * .16;
    float R0 = 1.06 + .03 * sin(t * .21 + sd);
    float along = s.x / A.x; // 0 no alto do arco, cresce para as pontas
    float my = m.y * ink;

    // Amêndoa: largura irregular, carga de tinta que falha e volta.
    float load = vn(vec3(along * 3.2 + sd, er * 2., tz * 1.5));
    float wid = .050 * (.55 + .9 * load);
    float dd = abs(er - R0);
    float band = smoothstep(wid, wid - .012, dd);
    float brim = band * smoothstep(wid - .022, wid - .006, dd);
    float tex = .35 + .65 * vn(vec3(s * 5. + sd, tz * 2.));
    float grow = smoothstep(my * 1.25, my * 1.25 - .18, along);
    col = glaze(col, vec3(.50, .56, .28),
                (band * tex * .6 + brim * .5) * grow * smoothstep(0., .2, my) *
                edge * pgran);

    // Faixas: três pinceladas largas por fora, cada uma mais curta.
    float lane = (er - R0 - .075) / .078;
    float li = floor(lane);
    float inl = step(0., lane) * step(lane, 3.);
    float bw = .30 + .16 * vn(vec3(along * 4., li + sd, 2.));
    float stroke = smoothstep(bw + .08, bw - .04, abs(fract(lane) - .5)) * inl;
    float len = .62 - .13 * li + .08 * sin(t * .1 + li * 2. + sd);
    float tip = smoothstep(len * my * 1.2, len * my * 1.2 - .20, along);
    float dry = .30 + .70 * vn(vec3(er * 46., along * 4., 1. + li));
    col = glaze(col, vec3(.98, .79, .22),
                stroke * tip * dry * 1.05 * smoothstep(.1, .5, my) * edge);

    // Arcos finos roxos por dentro, que falham de vez em quando.
    float arcs = 0.;
    for (int k = 1; k <= 2; k++) {
      float fk = float(k);
      float da = abs(er - R0 + .085 + .042 * fk);
      float gap = smoothstep(.30, .42, vn(vec3(along * 5. + fk * 7. + sd, tz, fk)));
      arcs += smoothstep(1.3 * px, .3 * px, da) * gap *
              smoothstep(.72 * my, .72 * my - .2, along);
    }
    col = mix(col, vec3(.52, .18, .56), clamp(arcs, 0., 1.) * .75 * my * edge);
  }

  // --- Hachura (nos quatro cantos, entre a amêndoa e a borda) --------------
  {
    vec2 lc = vec2(.47, .62) + .025 * vec2(sin(t * .13 + sd), cos(t * .17));
    vec2 u = rot(-.62 + .10 * sin(t * .09 + sd)) * (s - lc * A);
    float leaf = length(vec2(u.x, abs(u.y) + .34)) - .42;
    float inside = smoothstep(.0, -.025, leaf + (vn(vec3(u * 9., sd)) - .5) * .05);
    float row = floor(u.y * 24.);
    float ry = abs(fract(u.y * 24.) - .5);
    float seg = fract(u.x * 7. + row * .37 + t * .03 * (mod(row, 2.) * 2. - 1.));
    float dash = smoothstep(.28, .16, ry) * smoothstep(.0, .06, seg) *
                 smoothstep(.70, .60, seg);
    col = glaze(col, vec3(.92, .42, .12),
                dash * inside * smoothstep(.25, .9, m.y) * .9 * ink * edge * pgran *
                (.5 + .8 * vn(vec3(u * 14., row))));
  }

  // --- Recortes (pétalas da azul, na faixa do meio) ------------------------
  // Triângulos apontando para fora ou para dentro, em roda; a dobra faz deles
  // losangos e estrelas. Bolinhas e listras se alternam, sempre no mesmo passo.
  if (m.z > .01) {
    for (int i = 0; i < 6; i++) {
      float fi = float(i);
      float hk = h11(fi * 3.1 + sd);
      float ap = smoothstep(fi * .10, fi * .10 + .40, m.z) * ink * edge;
      bool outer = i < 3;
      float a0 = outer ? (.27 + .52 * fi) : (i < 5 ? .52 + .52 * (fi - 3.) : .785);
      float ang = a0 + (hk - .5) * .30 +
                  .13 * sin(t * (.07 + .02 * fi) * (1. + en) + fi * 2.1 + sd);
      float rad = (outer ? .60 : (i < 5 ? .33 : .80)) +
                  .035 * sin(t * .09 + fi * 1.7 + sd);
      vec2 er = vec2(cos(ang), sin(ang));
      // Leva a roda para o formato da área.
      vec2 e2 = er * er;
      vec2 c = er * rad * A / sqrt(sqrt(e2.x * e2.x + e2.y * e2.y));
      float flip = (i == 1 || i == 3) ? -1. : 1.;
      // Cada recorte cai um pouco torto, como colado à mão.
      float tw = (h11(fi * 9.7 + sd) - .5) * 1.1 + .10 * sin(t * .05 + fi);
      vec2 ax = rot(tw) * er;
      vec2 dq = sh - c;
      vec2 u = vec2(dot(dq, vec2(-ax.y, ax.x)), -flip * dot(dq, ax));
      vec2 dq2 = dq - vec2(.013, .017);
      vec2 us = vec2(dot(dq2, vec2(-ax.y, ax.x)), -flip * dot(dq2, ax));
      float grow = .5 + .5 * ap;
      float d;
      float ds;
      if (i < 5) {
        vec2 tq = (outer ? vec2(.085 + .05 * hk, .34) : vec2(.07, .22)) * grow;
        d = sdTri(u + vec2(0., tq.y * .5), tq);
        ds = sdTri(us + vec2(0., tq.y * .5), tq);
      } else {
        float r1 = .105 * grow;
        d = max(length(u) - r1, r1 * .9 - length(u - vec2(0., r1 * .5)));
        ds = max(length(us) - r1, r1 * .9 - length(us - vec2(0., r1 * .5)));
      }
      col *= 1. - .30 * ap * uPaper * smoothstep(.02, -.004, ds);
      vec3 sc = i == 0 || i == 4 ? vec3(.08, .13, .38)
              : (i == 1 || i == 5 ? vec3(.13, .32, .72)
              : (i == 2 ? vec3(.12, .44, .60) : vec3(.46, .68, .88)));
      float pat = 0.;
      if (i == 1 || i == 4) {
        pat = smoothstep(.30, .22, length(fract(u * 26.) - .5));
      } else if (i == 2 || i == 3) {
        pat = smoothstep(.30, .20, abs(fract(u.y * 26.) - .5));
      }
      sc = mix(sc, vec3(.82, .89, .96), pat * .75);
      sc *= .82 + .30 * vn(vec3(u * 9., fi));
      d += (vn(vec3(u * 16., fi + sd)) - .5) * .012; // tesoura
      float a = smoothstep(px, -px, d) * ap;
      col = mix(col, sc * (.97 + grain * .2), a * .95);
    }
  }

  // --- Gotas (faixa do meio, fora do miolo) --------------------------------
  vec3 dpig = mw.x * vec3(.78, .18, .44) + mw.y * vec3(.88, .40, .12) +
              mw.z * vec3(.12, .24, .58) + mw.w * vec3(.02, .02, .03);
  {
    float G = 3.0;
    vec2 gp = s * G;
    vec2 base = floor(gp);
    float kshare = smoothstep(.3, .8, mw.w);
    float dens = (.12 * m.x + .40 * m.y + .36 * m.w + .30 * uSplash) * ink;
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
        vec2 cn = c / G / A;
        cn *= cn;
        float cr = sqrt(sqrt(cn.x * cn.x + cn.y * cn.y));
        float zone = smoothstep(.36, .50, cr) * smoothstep(.92, .80, cr);
        float rad = (.05 + .26 * r1.x * r1.x * r1.y + .10 * kshare) *
                    smoothstep(0., .18, ph);
        float life = 1. - smoothstep(.78, 1., ph);
        vec2 dv = gp - c;
        float wobd = (vn(vec3(dv * 1.4 / max(rad, .05) + id, k)) - .5) * .35;
        float dd = length(dv) - rad * (1. + wobd);
        float pw = px * G;
        float disc = smoothstep(pw, -pw, dd);
        float rim = disc * smoothstep(-rad * .28, 0., dd);
        float body = mix(.30 + .35 * vn(vec3(gp * 5., k)), 1., kshare);
        float dn = (disc * body + rim * .7) * mix(1.1, 5., kshare);
        // Haste do borrão de nanquim, sempre no raio: aponta para o centro.
        vec2 dir = normalize(c + vec2(.001, 0.));
        float st = sdSeg(gp, c, c - dir * rad * (2.5 + 3. * r0.x));
        dn += smoothstep(pw * 1.6, pw * .4, st) * 4. * kshare;
        col = glaze(col, dpig, dn * life * edge * zone);
      }
    }
  }

  // --- Fios ----------------------------------------------------------------
  vec3 linePig = mw.x * vec3(.36, .14, .46) + mw.y * vec3(.52, .18, .56) +
                 mw.z * vec3(.08, .12, .38) + mw.w * vec3(.03, .03, .04);
  linePig = mix(vec3(.25), linePig, ink);
  float lines = echo * mix(1., .75 - .35 * m.y, ink);
  {
    // Riscos retos saindo do centro, dobrados também na diagonal (nanquim).
    vec2 sk = sh.y > sh.x ? sh.yx : sh;
    sk += (vec2(vn(vec3(s * 2., sd + 1.)), vn(vec3(s * 2., sd + 2.))) - .5) * .09;
    float kw = max(smoothstep(.2, .8, m.w), 1. - ink);
    if (kw > .01) {
      for (int i = 0; i < 4; i++) {
        float fi = float(i);
        float ang = .78 * h11(fi * 4.3 + sd + 8.) +
                    .09 * sin(t * (.06 + .02 * fi) + fi * 2. + sd);
        vec2 dir = vec2(cos(ang), sin(ang));
        float r0 = .10 + .30 * h11(fi + sd);
        float r1 = .50 + .42 * h11(fi * 2.7 + sd + 5.) + .08 * sin(t * .08 + fi * 3. + sd);
        lines += smoothstep(1.1 * px, .3 * px, sdSeg(sk, dir * r0, dir * r1 * A.x)) *
                 kw * .85;
      }
    }
  }
  col = mix(col, linePig, clamp(lines, 0., 1.) * edge * .85);

  // --- Respingos (só no nanquim e aprendendo) ------------------------------
  {
    float G = 24.;
    vec2 gp = s * G;
    vec2 id = floor(gp);
    float k = floor(t * .04 + h21(id + sd) * 9.);
    vec2 r = h22(id + sd + k * 3.7);
    float clump = vn(vec3(s * 3.1 + sd, t * .02));
    float dens = (.30 * m.w + .12 * m.y + .5 * uSplash) * ink *
                 smoothstep(.35, .75, clump) * smoothstep(.30, .55, rr);
    float rad = .03 + .17 * r.x * r.x * r.x;
    float dd = length(gp - (id + .18 + .64 * r)) - rad;
    float dot_ = smoothstep(px * G, -px * G, dd) *
                 step(h21(id * 2.3 + sd + k), dens);
    col = glaze(col, dpig, dot_ * 2.2 * smoothstep(.95, .7, rr) * edge);
  }

  // --- Saída ---------------------------------------------------------------
  // Papel: a pintura como ela é. Escuro: o pigmento vira luz, o nanquim vira
  // tinta branca, e o fundo fica transparente.
  // No escuro, lê quanto de cada cor a tinta absorveu e devolve o oposto em
  // luz: o que no papel seria amarelo ralo aqui acende amarelo vivo.
  vec3 rel = clamp(col / paper, .002, 1.);
  vec3 ab = -log(rel);
  float amx = max(ab.r, max(ab.g, ab.b));
  float ami = min(ab.r, min(ab.g, ab.b));
  float sat = (amx - ami) / max(amx, .001);
  vec3 hue = (amx - ab) / max(amx - ami, .001);
  vec3 tint = mix(vec3(1.), hue, clamp(sat * 1.6, 0., 1.));
  tint = mix(tint, vec3(1.), .10 + .25 * smoothstep(1.2, 3., ami));
  float a = 1. - exp(-amx * 2.0);
  // Cor da aura: gira o matiz da luz sem mexer no branco do nanquim.
  float ch = cos(uHue);
  float sh_ = sin(uHue);
  vec3 kk = vec3(.57735);
  tint = tint * ch + cross(kk, tint) * sh_ + kk * dot(kk, tint) * (1. - ch);
  // O branco não tem matiz para girar: com cor escolhida, ele é tingido.
  vec3 dye = vec3(1., .30, .55);
  dye = dye * ch + cross(kk, dye) * sh_ + kk * dot(kk, dye) * (1. - ch);
  float gray = 1. - clamp(sat * 1.6, 0., 1.);
  tint = mix(tint, mix(dye, vec3(1.), .25), gray * .85 * smoothstep(0., .08, abs(uHue)));
  tint = clamp(tint, 0., 1.);
  vec4 dark = vec4(tint * a, a);
  float pa = 1.;
  vec4 light = vec4(col * pa, pa);
  fragColor = mix(dark, light, uPaper);
}
