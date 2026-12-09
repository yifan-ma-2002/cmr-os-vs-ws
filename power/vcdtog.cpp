// Copyright 2026 Yifan Ma. SPDX-License-Identifier: Apache-2.0 (see LICENSE_SW)
// cm_power_20261209: streaming VCD toggle/duty counter. Reads VCD from stdin (or a FIFO), never stores it.
// Output TSV: name  width  bit  toggles  high_time ; plus header lines "#t_start", "#t_end".
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>
#include <unordered_map>
#include <cstdint>
struct Sig { std::string name; int w; std::vector<char> val; std::vector<uint64_t> tog, high, rise; };
int main(int argc, char** argv) {
  FILE* f = argc > 1 ? fopen(argv[1], "r") : stdin;
  FILE* o = fopen(argc > 2 ? argv[2] : "toggles.tsv", "w");
  static char buf[1 << 20];
  std::unordered_map<std::string, int> id2;
  std::vector<Sig> sigs; std::vector<std::string> scope;
  std::vector<std::vector<int>> idsig;  // id index -> signal indices (aliases)
  bool body = false; uint64_t t = 0, t0 = UINT64_MAX; bool first = true;
  auto setbit = [&](Sig& s, int b, char v) {
    char& cur = s.val[b];
    if (cur == v) return;
    if (!first) { if ((cur == '0' && v == '1') || (cur == '1' && v == '0')) s.tog[b]++; }
    if (v == '1') s.rise[b] = t; else if (cur == '1') s.high[b] += t - s.rise[b];
    cur = v;
  };
  while (fgets(buf, sizeof buf, f)) {
    char* p = buf; while (*p == ' ' || *p == '\t') p++;
    if (!body) {
      if (!strncmp(p, "$scope", 6)) { char k[64], n[4096]; sscanf(p, "$scope %63s %4095s", k, n); scope.push_back(n); }
      else if (!strncmp(p, "$upscope", 8)) { if (!scope.empty()) scope.pop_back(); }
      else if (!strncmp(p, "$var", 4)) {
        char ty[64], id[64], nm[4096], rng[256] = ""; int w;
        int n = sscanf(p, "$var %63s %d %63s %4095s %255s", ty, &w, id, nm, rng);
        std::string sp; for (size_t i = 0; i < scope.size(); i++) { if (i) sp += '.'; sp += scope[i]; }
        if (argc > 3 && sp != argv[3]) continue;  // keep only vars declared directly in the given scope
        std::string full = sp + '.';
        full += nm; if (n == 5 && rng[0] == '[') full += std::string(" ") + rng;
        Sig s; s.name = full; s.w = w; s.val.assign(w, 'x'); s.tog.assign(w, 0); s.high.assign(w, 0); s.rise.assign(w, 0);
        sigs.push_back(s);
        auto it = id2.find(id);
        if (it == id2.end()) { id2[id] = idsig.size(); idsig.push_back({(int)sigs.size() - 1}); }
        else idsig[it->second].push_back(sigs.size() - 1);
      } else if (!strncmp(p, "$enddefinitions", 15)) body = true;
      continue;
    }
    char c = p[0];
    if (c == '#') { t = strtoull(p + 1, nullptr, 10); if (t0 == UINT64_MAX) t0 = t; else first = false; continue; }
    if (c == '$' || c == '\n' || c == 0) continue;
    if (c == 'b' || c == 'B') {
      char* sp = strchr(p, ' '); if (!sp) continue; *sp = 0; char* id = sp + 1; id[strcspn(id, "\r\n")] = 0;
      auto it = id2.find(id); if (it == id2.end()) continue;
      const char* v = p + 1; int L = strlen(v);
      for (int si : idsig[it->second]) { Sig& s = sigs[si];
        for (int b = 0; b < s.w; b++) { char vb = (b < L) ? v[L - 1 - b] : (v[0] == '1' ? '0' : v[0]); setbit(s, b, vb); } }
    } else if (c == '0' || c == '1' || c == 'x' || c == 'z' || c == 'X' || c == 'Z') {
      char* id = p + 1; id[strcspn(id, "\r\n")] = 0;
      auto it = id2.find(id); if (it == id2.end()) continue;
      for (int si : idsig[it->second]) setbit(sigs[si], 0, c);
    }
  }
  fprintf(o, "#t_start\t%llu\n#t_end\t%llu\n", (unsigned long long)t0, (unsigned long long)t);
  for (auto& s : sigs) for (int b = 0; b < s.w; b++) {
    uint64_t h = s.high[b]; if (s.val[b] == '1') h += t - s.rise[b];
    fprintf(o, "%s\t%d\t%d\t%llu\t%llu\n", s.name.c_str(), s.w, b, (unsigned long long)s.tog[b], (unsigned long long)h);
  }
  fclose(o); return 0;
}
