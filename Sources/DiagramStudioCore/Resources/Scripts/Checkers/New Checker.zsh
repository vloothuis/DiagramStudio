#!/bin/zsh
# A checker for Diagram Studio. New Script in Settings > Checks made it from
# a template; change it to check what you need. Turn it on in Settings >
# Checks.
#
# A checker reads the whole document on standard input and prints one
# finding per line, in one of these forms:
#
#   12:5: The message
#   12:5: warning: The message
#   12:5-9: note: The message
#   12:5-14:3: error: The message
#
# Lines and columns count from 1, and columns count characters. The end
# after "-" is the last column of the finding. The document does not change.
#
# Diagram Studio sets these variables:
#   DIAGRAM_STUDIO_FILE      the document's path, or empty when untitled
#   DIAGRAM_STUDIO_KIND      markdown, plantuml or mermaid
#   DIAGRAM_STUDIO_LANGUAGE  the language of the text, such as en or nl
#
# This example marks the words TODO and FIXME.

# Count characters, not bytes.
export LC_ALL=en_US.UTF-8

integer number=0 offset=0
while IFS= read -r line || [[ -n "$line" ]]; do
  number+=1
  offset=0
  rest=$line
  while [[ $rest =~ '(TODO|FIXME)' ]]; do
    print -r -- "$number:$(( offset + MBEGIN ))-$(( offset + MEND )): warning: $MATCH: finish this before you share the document."
    offset+=MEND
    rest=${rest[MEND+1,-1]}
  done
done
exit 0
