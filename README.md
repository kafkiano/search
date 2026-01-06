# Search

Made for LLMs and HUMANS.

Beats semantic search with complex embed models and vector databases IRL 👊

WHAT IS THIS???

A incredible-fast, grep-powered code search script that outputs structured JSON. It finds what you need in codebases without the overhead of semantic search systems.

Benchmark Proven: In real tests, this simple script found 14 matches across 3 files for exposeTranslations, while a semantic search system found only 12 matches across 2 files. Sometimes, simplicity just wins.

## Installation

```bash
# 1. Download the script
curl -O https://raw.githubusercontent.com/yourusername/search/main/search.sh

# 2. Make it executable
chmod +x search.sh

# 3. (Optional) Install globally
sudo cp search.sh /usr/local/bin/cs
```

## Basic Usage
```bash
# Search for a keyword
./search.sh "exposeTranslations"

# Search in a specific directory
./search.sh "login" /path/to/project

# Pipe to jq for pretty output
./search.sh "TODO" | jq '.'
```

## Smart Filtering Examples

### **Find & Rank**
```bash
# Get top 5 most relevant matches
./search.sh "keyword" | jq 'sort_by(-.score) | .[0:5]'

# Only high-confidence matches
./search.sh "exposeTranslations" | jq '[.[] | select(.score >= 15)]'
```

### **Smart Filtering**
```bash
# Only high-confidence matches (score ≥ 15)
./search.sh "exposeTranslations" | jq '[.[] | select(.score >= 15)]'

# Only configuration files
./search.sh "keyword" | jq '[.[] | select(.file | contains("config") or contains("local"))]'

# Exclude documentation files
./search.sh "keyword" | jq '[.[] | select(.type != "docs")]'

# Find exact variable assignments
./search.sh "exposeTranslations" | jq '[.[] | select(.content | contains("="))]'
```

### **Analysis & Reporting**
```bash
# Group matches by file
./search.sh "exposeTranslations" | jq 'group_by(.file) | map({
  file: .[0].file,
  matches: length,
  max_score: map(.score) | max,
  lines: map(.line)
})'

# Summary report
./search.sh "exposeTranslations" | jq '
  "=== Search Results ===\n" +
  "Total matches: \(length)\n" +
  "Files affected: \(map(.file) | unique | length)\n" +
  "Primary matches: \(map(select(.score >= 15)) | length)\n" +
  "\nTop files:" +
  (group_by(.file) | map("  \(.[0].file): \(length) matches") | join("\n"))
'

# Export to CSV
./search.sh "keyword" | jq -r '["File","Line","Score","Content"], (.[] | [.file, .line, .score, .content]) | @csv'

# Extract just file paths for processing
./search.sh "brokenFeature" | jq -r '.[].file' | xargs -I {} echo "Fixing: {}"
```

## Quick Reference Table
| Task | Command |
|------|---------|
| **Find all occurrences** | `./search.sh "functionName"` |
| **See matches with context** | `./search.sh "keyword" \| jq '.[] \| {file, line, context}'` |
| **Check config values** | `./search.sh "true\|false" \| jq 'select(.content \| contains(":"))'` |
| **Track down TODOs** | `./search.sh "TODO\|FIXME\|HACK"` |
| **Compare with semantic** | Use both: semantic for understanding, this for exact matches |

## Pro Tips
1. **Pipe to less**: `./search.sh "keyword" | jq '.' | less`
2. **Search multiple terms**: `./search.sh "login\|auth\|password"`
3. **Case-sensitive search**: Edit script: remove `-i` flag from `grep`
4. **Add file types**: Edit `INCLUDE_PATTERNS` array in script
5. **Global install**: `sudo cp search.sh /usr/local/bin/cs`