#!/bin/bash
# Scans a git tree, and optionally a commit message, for personal identifiers before it is published
# (CL-018). publish-public.sh runs it; it also runs on its own against any tree as a dry check.
#
# usage: WD_SCAN_RX='<regex>' [WD_SCAN_ALLOWED='<regex>'] scripts/scan-public-tree.sh <tree-ish|directory> [message-file]
#
# Given a directory (a mounted DMG, a built .app), it scans the files on disk the same way, so a
# release image is checked before it is uploaded. Expand installer packages first
# (pkgutil --expand-full), since a .pkg is an archive the scan cannot read.
#
# Nothing in the tree is skipped:
#   - every path name;
#   - every blob, text or binary, byte for byte, and again with NUL bytes removed (UTF-16 text in
#     .strings, plists, Assets.car and other compiled resources);
#   - the deflated text chunks of PNG files (zTXt, iTXt);
#   - the commit message, when a file is given.
# Archives whose contents it cannot read (zip, gz, dmg, …) fail the scan instead of passing unread.
# Exit 0 when clean, 1 when anything matched or could not be read, 2 on bad usage.
set -euo pipefail
TREE="${1:?usage: scan-public-tree.sh <tree-ish|directory> [message-file]}"
MESSAGE_FILE="${2:-}"
: "${WD_SCAN_RX:?WD_SCAN_RX is not set}"
export WD_SCAN_ALLOWED="${WD_SCAN_ALLOWED:-}"
if [ -d "$TREE" ]; then
  export WD_SCAN_DIR="$TREE"
else
  export WD_SCAN_DIR=""
  git rev-parse --verify --quiet "$TREE^{tree}" >/dev/null || { echo "not a tree or directory: $TREE" >&2; exit 2; }
fi
if [ -n "$MESSAGE_FILE" ] && [ ! -f "$MESSAGE_FILE" ]; then
  echo "message file not found: $MESSAGE_FILE" >&2; exit 2
fi
export WD_SCAN_MESSAGE_FILE="$MESSAGE_FILE"

list_entries() {
  if [ -n "$WD_SCAN_DIR" ]; then
    (cd "$WD_SCAN_DIR" && find . -type f -print0)
  else
    git ls-tree -r -z "$TREE"
  fi
}

list_entries | perl -e '
use strict; use warnings;
use IO::Uncompress::Inflate qw(inflate);
local $/ = "\0";
my $rx = qr/$ENV{WD_SCAN_RX}/i;
my $allowed = length $ENV{WD_SCAN_ALLOWED} ? qr/$ENV{WD_SCAN_ALLOWED}/i : undef;
my @hits;

sub hit {
    my ($text) = @_;
    $text =~ s/$allowed//g if $allowed;
    return $text =~ $rx;
}

# PNG zTXt and iTXt chunks are deflated, so a plain byte scan cannot see their text.
sub png_texts {
    my ($data) = @_;
    my @out;
    return @out unless substr($data, 0, 8) eq "\x89PNG\r\n\x1a\n";
    my $pos = 8;
    while ($pos + 12 <= length $data) {
        my ($len, $type) = unpack("N a4", substr($data, $pos, 8));
        last if $pos + 12 + $len > length $data;
        my $body = substr($data, $pos + 8, $len);
        my $z;
        if ($type eq "zTXt") {
            my $nul = index($body, "\0");
            $z = substr($body, $nul + 2) if $nul >= 0;
        } elsif ($type eq "iTXt") {
            my $nul = index($body, "\0");
            if ($nul >= 0 && substr($body, $nul + 1, 1) eq "\1") {
                my $lang = index($body, "\0", $nul + 3);
                my $kw = $lang >= 0 ? index($body, "\0", $lang + 1) : -1;
                $z = substr($body, $kw + 1) if $kw >= 0;
            }
        }
        if (defined $z) {
            my $plain;
            push @out, (inflate(\$z => \$plain) ? $plain : undef);
        }
        $pos += 12 + $len;
    }
    return @out;
}

my $opaque = qr/\.(zip|gz|tgz|bz2|xz|7z|rar|dmg|pkg|xip|ipa|jar|aar|apk|docx|xlsx|pptx|key|numbers|pages)$/i;

while (my $entry = <STDIN>) {
    chomp $entry;
    my ($path, $sha);
    if (length $ENV{WD_SCAN_DIR}) {
        ($path = $entry) =~ s{^\./}{};
    } else {
        my $meta;
        ($meta, $path) = split /\t/, $entry, 2;
        my (undef, $type, $id) = split / /, $meta;
        next unless $type eq "blob";
        $sha = $id;
    }
    push @hits, "$path: identifier in the file name" if hit($path);
    if ($path =~ $opaque) {
        push @hits, "$path: archive cannot be scanned; unpack it or keep it out of the public tree";
        next;
    }
    my $data;
    if (defined $sha) {
        $data = `git cat-file blob $sha`;
        die "git cat-file failed for $path\n" if $?;
    } else {
        open my $in, "<:raw", "$ENV{WD_SCAN_DIR}/$path" or die "cannot read $path\n";
        local $/; $data = <$in>; $data = "" unless defined $data;
    }
    if (hit($data)) { push @hits, "$path: identifier in the contents"; next; }
    (my $squeezed = $data) =~ s/\0//g;
    if ($squeezed ne $data && hit($squeezed)) { push @hits, "$path: identifier in UTF-16 text"; next; }
    for my $text (png_texts($data)) {
        if (!defined $text) { push @hits, "$path: compressed PNG text chunk cannot be read"; last; }
        if (hit($text)) { push @hits, "$path: identifier in a compressed PNG text chunk"; last; }
    }
}

if (length $ENV{WD_SCAN_MESSAGE_FILE}) {
    open my $fh, "<", $ENV{WD_SCAN_MESSAGE_FILE} or die "cannot read the message file\n";
    local $/; my $msg = <$fh>;
    push @hits, "commit message: identifier in the message" if hit($msg);
}

if (@hits) { print STDERR "$_\n" for @hits; exit 1; }
'
