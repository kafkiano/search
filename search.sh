#!/bin/bash
# search.sh - Smart search with minified content handling
# Usage: ./search.sh "keyword" [directory]

KEYWORD="${1}"
SEARCH_ROOT="${2:-.}"
MAX_RESULTS="${SEARCH_MAX_RESULTS:-1000}"
MAX_CONTENT_LENGTH="${SEARCH_MAX_CONTENT:-500}"
MINIFIED_THRESHOLD=1000

if [[ -z "$KEYWORD" ]]; then
    echo "Usage: $0 <keyword> [<directory>]" >&2
    exit 1
fi

# First pass: Count results
echo "Counting matches..." >&2
total_matches=$(grep -r -i \
    --exclude-dir=.git --exclude-dir=node_modules \
    --exclude-dir=__pycache__ --exclude-dir=dist \
    --include="*.js" --include="*.ts" --include="*.py" \
    --include="*.java" --include="*.go" --include="*.rs" \
    --include="*.md" --include="*.txt" --include="*.json" \
    --include="*.yml" --include="*.yaml" --include="*.xml" \
    --include="*.css" --include="*.scss" --include="*.less" \
    --include="*.html" --include="*.vue" --include="*.jsx" \
    --include="*.php" --include="*.rb" \
    -- "$KEYWORD" "$SEARCH_ROOT" 2>/dev/null | wc -l)

echo "Found $total_matches total matches" >&2

if [[ $total_matches -gt $MAX_RESULTS ]]; then
    echo "ERROR: Too many results ($total_matches > $MAX_RESULTS). Please refine your search." >&2
    echo "       To override, run: SEARCH_MAX_RESULTS=$((total_matches + 100)) $0 \"$KEYWORD\" \"$SEARCH_ROOT\"" >&2
    exit 1
fi

echo "Processing results..." >&2
echo "["
first=true

# Use process substitution to avoid pipeline subshell issues
while IFS=: read -r file line_num content; do
    [[ -z "$file" ]] && continue

    if ! [[ "$line_num" =~ ^[0-9]+$ ]]; then
        continue
    fi

    # Check if content is minified (avoid local variables)
    is_minified_val=false
    processed_content=""

    # Check if line is very long
    if [[ ${#content} -gt $MINIFIED_THRESHOLD ]]; then
        # Count spaces (minified code has few spaces)
        spaces=$(echo "$content" | tr -cd ' ' | wc -c)
        ratio=$(( (spaces * 100) / ${#content} ))
        if [[ $ratio -lt 5 ]]; then
            is_minified_val=true
        fi
    fi

    # Extract context around keyword in long lines
    if [[ ${#content} -le $MAX_CONTENT_LENGTH ]]; then
        processed_content="$content"
    else
        # Find the position of the keyword (case-insensitive)
        keyword_lower=$(echo "$KEYWORD" | tr '[:upper:]' '[:lower:]')
        content_lower=$(echo "$content" | tr '[:upper:]' '[:lower:]')
        pos=$(echo "$content_lower" | grep -b -o "$keyword_lower" | head -1 | cut -d: -f1 2>/dev/null)

        if [[ -n "$pos" && "$pos" -ge 0 ]]; then
            start=$((pos - MAX_CONTENT_LENGTH/2))
            [[ $start -lt 0 ]] && start=0
            end=$((start + MAX_CONTENT_LENGTH))

            prefix=""
            [[ $start -gt 0 ]] && prefix="[...] "
            suffix=""
            [[ $end -lt ${#content} ]] && suffix=" [...]"

            processed_content="${prefix}${content:$start:$((MAX_CONTENT_LENGTH - ${#prefix} - ${#suffix}))}${suffix}"
        else
            processed_content="${content:0:$((MAX_CONTENT_LENGTH - 4))} ..."
        fi

        if [[ "$is_minified_val" == true ]]; then
            processed_content="[MINIFIED] $processed_content"
        fi
    fi

    # Calculate score
    score=1
    [[ "$content" =~ $KEYWORD ]] && ((score += 10))
    [[ "$is_minified_val" == true ]] && ((score -= 3))

    # CSS/HTML specific boosts
    if [[ "$file" =~ \.(css|scss|less)$ ]]; then
        if [[ "$content" =~ \.$KEYWORD ]] || [[ "$content" =~ \#$KEYWORD ]]; then
            ((score += 15))
        fi
    fi

    # Escape for JSON (avoid function call)
    escaped_file=$(echo "$file" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\t/\\t/g' -e 's/\n/\\n/g' -e 's/\r/\\r/g')
    escaped_content=$(echo "$processed_content" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\t/\\t/g' -e 's/\n/\\n/g' -e 's/\r/\\r/g')

    # Output
    if [[ "$first" == "true" ]]; then
        first=false
    else
        echo ","
    fi

    printf '  {"file": "%s", "line": %d, "score": %d, "minified": %s, "content": "%s"}' \
           "$escaped_file" \
           "$line_num" \
           "$score" \
           "$([[ "$is_minified_val" == true ]] && echo true || echo false)" \
           "$escaped_content"

done < <(grep -r -n -i \
    --exclude-dir=.git --exclude-dir=node_modules \
    --exclude-dir=__pycache__ --exclude-dir=dist \
    --include="*.js" --include="*.ts" --include="*.py" \
    --include="*.java" --include="*.go" --include="*.rs" \
    --include="*.md" --include="*.txt" --include="*.json" \
    --include="*.yml" --include="*.yaml" --include="*.xml" \
    --include="*.css" --include="*.scss" --include="*.less" \
    --include="*.html" --include="*.vue" --include="*.jsx" \
    --include="*.php" --include="*.rb" \
    -- "$KEYWORD" "$SEARCH_ROOT" 2>/dev/null)

echo -e "\n]"
