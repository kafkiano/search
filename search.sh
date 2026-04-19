#!/usr/bin/env bash
# search.sh — BM25-scored code search with subword tokenization.
#
# score(D, Q) = Σ_{t in Q}  IDF(t) · ( tf(t,D) · (k1+1) ) /
#                           ( tf(t,D) + k1 · (1 - b + b · |D|/avgdl) )
#
#   IDF(t) = ln( (N - df(t) + 0.5) / (df(t) + 0.5) + 1 )   [Lucene variant]
#   k1=1.5, b=0.75 by default (Okapi)
#
# Plus: subword tokenization (camelCase/snake_case/kebab/dot), code-word
# boundary matching, co-occurrence bonus, path priors, filename match
# bonus, and literal-phrase bonus.
#
# Usage: ./search.sh [options] "query" [directory]
#   -k N     top N results             (default 25)
#   -f       score whole files, not lines
#   -m S     drop results below score S
#   --k1 V   BM25 k1                   (default 1.5)
#   --b  V   BM25 b                    (default 0.75)
#   -h       help
#
# Env: BM25_K1 BM25_B BM25_TOP BM25_MAX_CONTENT BM25_MIN_SCORE

set -u

K1=${BM25_K1:-1.5}
B=${BM25_B:-0.75}
TOP=${BM25_TOP:-25}
MAX_CONTENT=${BM25_MAX_CONTENT:-300}
MIN_SCORE=${BM25_MIN_SCORE:-0}
MODE=lines

usage() { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)  usage; exit 0 ;;
    -k|--top)   TOP="$2"; shift 2 ;;
    -m|--min)   MIN_SCORE="$2"; shift 2 ;;
    -f|--files) MODE=files; shift ;;
    --k1)       K1="$2"; shift 2 ;;
    --b)        B="$2"; shift 2 ;;
    --)         shift; break ;;
    -*)         echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
    *)          break ;;
  esac
done

QUERY="${1:-}"
ROOT="${2:-.}"
[[ -z "$QUERY" ]] && { usage >&2; exit 2; }
[[ ! -d "$ROOT" ]] && { echo "not a directory: $ROOT" >&2; exit 2; }

INCLUDES=(
  --include='*.js'   --include='*.jsx'  --include='*.ts'   --include='*.tsx'
  --include='*.mjs'  --include='*.cjs'  --include='*.vue'  --include='*.svelte'
  --include='*.py'   --include='*.rb'   --include='*.php'  --include='*.java'
  --include='*.kt'   --include='*.scala' --include='*.go'  --include='*.rs'
  --include='*.c'    --include='*.h'    --include='*.cpp'  --include='*.hpp'
  --include='*.cc'   --include='*.cs'   --include='*.swift'
  --include='*.sh'   --include='*.bash'
  --include='*.md'   --include='*.rst'  --include='*.txt'
  --include='*.json' --include='*.yaml' --include='*.yml'  --include='*.toml'
  --include='*.xml'  --include='*.html' --include='*.htm'
  --include='*.css'  --include='*.scss' --include='*.sass' --include='*.less'
  --include='*.sql'  --include='*.graphql' --include='*.proto'
  --include='Dockerfile' --include='Makefile'
)
EXCLUDES=(
  --exclude-dir=.git --exclude-dir=.hg --exclude-dir=.svn
  --exclude-dir=node_modules --exclude-dir=bower_components
  --exclude-dir=vendor --exclude-dir=dist --exclude-dir=build
  --exclude-dir=target --exclude-dir=__pycache__ --exclude-dir=.venv
  --exclude-dir=venv  --exclude-dir=.next --exclude-dir=.nuxt
  --exclude-dir=coverage --exclude-dir=.cache
  --exclude='*.min.js' --exclude='*.min.css' --exclude='*.map' --exclude='*.lock'
)

TMPDIR=$(mktemp -d); trap 'rm -rf "$TMPDIR"' EXIT

# ---------- tokenize the query ----------
# Portable across mawk/gawk/busybox awk (no backreferences in replacements).
mapfile -t TOKENS < <(
  printf '%s\n' "$QUERY" | awk '
    function subword_split(s,   i, n, ch, prev, nxt, out) {
      out = ""; n = length(s)
      for (i=1; i<=n; i++) {
        ch = substr(s, i, 1)
        if (i > 1) {
          prev = substr(s, i-1, 1)
          # lower/digit -> Upper : fooBar -> foo Bar
          if (ch ~ /[A-Z]/ && prev ~ /[a-z0-9]/) out = out " "
          # Upper -> Upper+lower : HTTPServer -> HTTP Server
          else if (ch ~ /[A-Z]/ && prev ~ /[A-Z]/ && i < n) {
            nxt = substr(s, i+1, 1)
            if (nxt ~ /[a-z]/) out = out " "
          }
        }
        out = out ch
      }
      return out
    }
    {
      s = subword_split($0)
      gsub(/[^A-Za-z0-9]+/, " ", s)
      n = split(tolower(s), a, " ")
      for (i=1;i<=n;i++) if (length(a[i]) >= 2) print a[i]
    }' | sort -u
)
NUM_TOKENS=${#TOKENS[@]}
[[ $NUM_TOKENS -eq 0 ]] && { echo "[]"; exit 0; }
LITERAL_Q=$(printf '%s' "$QUERY" | tr '[:upper:]' '[:lower:]')

# ---------- corpus stats (N files, total lines for avgdl) ----------
find "$ROOT" -type f \( \
     -name '*.js' -o -name '*.jsx' -o -name '*.ts' -o -name '*.tsx' \
  -o -name '*.mjs' -o -name '*.cjs' -o -name '*.vue' -o -name '*.svelte' \
  -o -name '*.py' -o -name '*.rb' -o -name '*.php' -o -name '*.java' \
  -o -name '*.kt' -o -name '*.scala' -o -name '*.go' -o -name '*.rs' \
  -o -name '*.c' -o -name '*.h' -o -name '*.cpp' -o -name '*.hpp' -o -name '*.cc' \
  -o -name '*.cs' -o -name '*.swift' \
  -o -name '*.sh' -o -name '*.bash' \
  -o -name '*.md' -o -name '*.rst' -o -name '*.txt' \
  -o -name '*.json' -o -name '*.yaml' -o -name '*.yml' -o -name '*.toml' \
  -o -name '*.xml' -o -name '*.html' -o -name '*.htm' \
  -o -name '*.css' -o -name '*.scss' -o -name '*.sass' -o -name '*.less' \
  -o -name '*.sql' -o -name '*.graphql' -o -name '*.proto' \
  -o -name 'Dockerfile' -o -name 'Makefile' \
  \) \
  -not -path '*/.git/*'         -not -path '*/node_modules/*' \
  -not -path '*/vendor/*'       -not -path '*/dist/*' \
  -not -path '*/build/*'        -not -path '*/__pycache__/*' \
  -not -path '*/target/*'       -not -path '*/.venv/*' \
  -not -path '*/venv/*' \
  -not -name '*.min.js'         -not -name '*.min.css' \
  -not -name '*.lock' \
  -print0 2>/dev/null > "$TMPDIR/files0"

N_FILES=$(tr -cd '\0' <"$TMPDIR/files0" | wc -c | tr -d ' ')
[[ $N_FILES -eq 0 ]] && { echo "[]"; exit 0; }

TOTAL_LINES=$(xargs -0 -a "$TMPDIR/files0" wc -l 2>/dev/null \
              | awk '{s+=$1} END{print s+0}')

# ---------- ONE grep pass for all tokens (ERE alternation) ----------
PATTERN=$(IFS='|'; printf '%s' "${TOKENS[*]}")
grep -rIHni -E "${INCLUDES[@]}" "${EXCLUDES[@]}" -- "$PATTERN" "$ROOT" \
     2>/dev/null > "$TMPDIR/hits" || true
[[ ! -s "$TMPDIR/hits" ]] && { echo "[]"; exit 0; }

# ---------- score in awk, emit TSV ----------
TOKENS_STR=$(IFS='|'; printf '%s' "${TOKENS[*]}")

awk -v TOKENS_STR="$TOKENS_STR" \
    -v LITERAL_Q="$LITERAL_Q" \
    -v N_FILES="$N_FILES" \
    -v TOTAL_LINES="$TOTAL_LINES" \
    -v K1="$K1" -v B="$B" \
    -v MAX_CONTENT="$MAX_CONTENT" \
    -v MODE="$MODE" '
function ci_pattern(tok,   i,ch,lo,up,out) {
  out=""
  for (i=1;i<=length(tok);i++) {
    ch=substr(tok,i,1); lo=tolower(ch); up=toupper(ch)
    if (lo==up) out=out ch; else out=out "[" lo up "]"
  }
  return out
}
function code_word_regex(tok) {
  # identifier boundary: prev = start-or-non-alnum; next = end-or-non-lowercase.
  # This lets camelCase splits count: "expose" matches "exposeTranslations"
  # (next char "T" is not lowercase) but NOT "exposure" (next char "u" is).
  return "(^|[^A-Za-z0-9])" ci_pattern(tok) "([^a-z]|$)"
}
function count_bounded(c, re,   cp, n) { cp=c; n=gsub(re,"",cp); return n }
function count_plain(c, tok,    cp, n) { cp=tolower(c); n=gsub(tok,"",cp); return n }
function bm25_term(tf, df, N, dl, avgdl, k1, b,   idf,num,den) {
  if (tf<=0) return 0
  idf = log((N - df + 0.5) / (df + 0.5) + 1.0)
  num = tf * (k1 + 1.0)
  den = tf + k1 * (1.0 - b + b * (dl / avgdl))
  return idf * (num / den)
}
function path_prior(f,   p,m) {
  m=1.0; p=tolower(f)
  if (p ~ /(^|\/)(tests?|__tests__|spec|specs)\//) m*=0.55
  if (p ~ /\.(test|spec)\.[a-z]+$/)                m*=0.55
  if (p ~ /(^|\/)(docs?|examples?|samples?)\//)    m*=0.75
  if (p ~ /(^|\/)(fixtures?|mocks?)\//)            m*=0.60
  if (p ~ /\.min\.(js|css)$/)                      m*=0.30
  return m
}
function filename_prior(f, lq, tarr, nt,   base,noext,m,i) {
  base=f; sub(/.*\//,"",base); noext=base; sub(/\.[A-Za-z0-9]+$/,"",noext)
  m=1.0
  if (lq != "" && index(tolower(base),  lq))  m*=1.35
  if (lq != "" && tolower(noext) == lq)       m*=1.50
  for (i=1;i<=nt;i++) if (index(tolower(noext), tarr[i])) m*=1.10
  return m
}
function trim(c, lq, tarr, nt,   lc,pos,i,lt,start,end,pref,suf) {
  if (length(c) <= MAX_CONTENT) return c
  lc = tolower(c); pos = 0
  if (lq != "") pos = index(lc, lq)
  if (pos == 0) {
    for (i=1;i<=nt;i++) { lt=index(lc,tarr[i]); if (lt>0 && (pos==0 || lt<pos)) pos=lt }
  }
  if (pos == 0) pos = 1
  start = pos - int(MAX_CONTENT/2); if (start<1) start=1
  end   = start + MAX_CONTENT; if (end>length(c)) end=length(c)
  pref = (start>1)           ? "[...] " : ""
  suf  = (end<length(c))     ? " [...]" : ""
  return pref substr(c, start, end-start+1) suf
}
BEGIN {
  NT = split(TOKENS_STR, T, "|")
  for (i=1;i<=NT;i++) { RE[i] = code_word_regex(T[i]); LOW[i] = T[i] }
  AVGDL = (N_FILES>0 && TOTAL_LINES>0) ? TOTAL_LINES / N_FILES : 100.0
}
{
  c1 = index($0, ":"); if (!c1) next
  file = substr($0, 1, c1-1); rest = substr($0, c1+1)
  c2 = index(rest, ":"); if (!c2) next
  lineno = substr(rest, 1, c2-1) + 0
  content = substr(rest, c2+1)
  matched_any = 0
  for (i=1;i<=NT;i++) {
    cb = count_bounded(content, RE[i])
    cp = count_plain(content, LOW[i])
    if (cb>0 || cp>0) {
      matched_any = 1
      K = file SUBSEP lineno
      TFB[K,i] += cb; TFP[K,i] += cp
      LC[K] = content
      LINES_SEEN[K] = 1
      FILES_SEEN[file] = 1
      FTFB[file,i] += cb; FTFP[file,i] += cp
    }
  }
  if (matched_any && lineno > FLEN[file]) FLEN[file] = lineno
}
END {
  # df(t): unique files containing token (prefer bounded, fall back to plain)
  for (i=1;i<=NT;i++) {
    db=0; dp=0
    for (f in FILES_SEEN) {
      if (FTFB[f,i] > 0) db++
      if (FTFP[f,i] > 0) dp++
    }
    DF[i] = (db>0) ? db : dp
    if (DF[i] < 1) DF[i] = 1
  }
  for (f in FILES_SEEN) if (FLEN[f] < 1) FLEN[f] = AVGDL

  if (MODE == "lines") {
    line_avgdl = 10.0   # a typical code line has ~10 tokens
    for (K in LINES_SEEN) {
      split(K, kp, SUBSEP); f = kp[1]; ln = kp[2]+0
      c = LC[K]
      cp = c; gsub(/[^A-Za-z0-9]+/, " ", cp)
      dl = 0; n = split(cp, ws, " "); for (w=1;w<=n;w++) if (length(ws[w])>0) dl++
      if (dl<1) dl=1

      s = 0.0; distinct_b = 0; total_b = 0
      for (i=1;i<=NT;i++) {
        tfb = TFB[K,i]+0; tfp = TFP[K,i]+0
        tf_use = (tfb>0) ? tfb : tfp * 0.4      # downweight substring-only hits
        if (tf_use > 0) {
          s += bm25_term(tf_use, DF[i], N_FILES, dl, line_avgdl, K1, B)
          if (tfb>0) { distinct_b++; total_b += tfb }
        }
      }
      if (s <= 0) continue
      # multi-token co-occurrence bonus
      if (NT > 1 && distinct_b > 1) {
        cov = distinct_b / NT
        s *= (1.0 + 0.9 * cov * cov)
      }
      # literal phrase bonus
      if (LITERAL_Q != "" && index(tolower(c), LITERAL_Q) > 0) s *= 1.35
      s *= path_prior(f) * filename_prior(f, LITERAL_Q, LOW, NT)

      printf "%.6f\t%s\t%d\t%d\t%d\t%s\n", \
        s, f, ln, total_b, distinct_b, trim(c, LITERAL_Q, LOW, NT)
    }
  } else {
    # file mode
    for (f in FILES_SEEN) {
      dl = FLEN[f]; if (dl<1) dl = AVGDL
      s = 0.0; distinct_b = 0; total_b = 0
      for (i=1;i<=NT;i++) {
        tfb = FTFB[f,i]+0; tfp = FTFP[f,i]+0
        tf_use = (tfb>0) ? tfb : tfp * 0.4
        if (tf_use > 0) {
          s += bm25_term(tf_use, DF[i], N_FILES, dl, AVGDL, K1, B)
          if (tfb>0) { distinct_b++; total_b += tfb }
        }
      }
      if (s <= 0) continue
      if (NT>1 && distinct_b>1) {
        cov = distinct_b / NT
        s *= (1.0 + 0.9 * cov * cov)
      }
      s *= path_prior(f) * filename_prior(f, LITERAL_Q, LOW, NT)

      # best representative line in this file
      best_ln = 0; best_score = -1; best_c = ""
      for (K in LINES_SEEN) {
        split(K, kp, SUBSEP); if (kp[1] != f) continue
        ln = kp[2]+0; ds=0; ts=0
        for (i=1;i<=NT;i++) { tb = TFB[K,i]+0; if (tb>0) { ds++; ts += tb } }
        lscore = ds*100 + ts
        if (lscore > best_score) { best_score = lscore; best_ln = ln; best_c = LC[K] }
      }
      printf "%.6f\t%s\t%d\t%d\t%d\t%s\n", \
        s, f, best_ln, total_b, distinct_b, trim(best_c, LITERAL_Q, LOW, NT)
    }
  }
}
' "$TMPDIR/hits" 2>/dev/null > "$TMPDIR/tsv"

[[ ! -s "$TMPDIR/tsv" ]] && { echo "[]"; exit 0; }

# ---------- sort + JSON ----------
LC_ALL=C sort -t$'\t' -k1,1 -g -r "$TMPDIR/tsv" \
| awk -F'\t' -v MIN="$MIN_SCORE" -v TOP="$TOP" '
BEGIN { print "["; n=0 }
($1+0) >= (MIN+0) {
  if (n >= TOP+0) next
  n++
  file=$2; content=$6
  gsub(/\\/,"\\\\",file);    gsub(/"/,"\\\"",file)
  gsub(/\\/,"\\\\",content); gsub(/"/,"\\\"",content)
  gsub(/\t/,"\\t",content);  gsub(/\r/,"\\r",content)
  if (n>1) printf(",\n")
  printf("  {\"file\": \"%s\", \"line\": %s, \"score\": %.4f, \"matches\": %s, \"tokens_hit\": %s, \"content\": \"%s\"}",
         file, $3, $1, $4, $5, content)
}
END { if (n>0) printf("\n"); print "]" }
'
