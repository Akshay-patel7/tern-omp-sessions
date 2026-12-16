# Read only omp metadata, off Tern's UI thread. Perl and JSON::PP ship with macOS.
use strict;
use warnings;
use JSON::PP qw(decode_json encode_json);
use Encode qw(encode_utf8 decode_utf8);

my ($root, $cutoff) = @ARGV;
my $search = $cutoff eq '--all';
my $keep = decode_json(do { local $/; <STDIN> });
open my $inspect, '-|', 'tern', 'inspect', '--json' or die "Cannot inspect Tern: $!";
my $window = decode_json(do { local $/; <$inspect> });
close $inspect or die "Tern inspection failed";

# Tern reports a path even before omp actually creates the session file.
# Match by the file's identity, so /tmp and /private/tmp are equivalent.
my (%open, %panes, %files);
for my $pane (@{$window->{panes}}) {
    my $path = $pane->{omp_session_file} or next;
    next unless $path =~ m{^/};
    my ($dev, $ino) = stat encode_utf8($path);
    next unless defined $ino && -f _;
    push @{$open{"$dev:$ino"}}, "$pane->{pane}";
}

sub names {
    my ($dir) = @_;
    opendir my $dh, $dir or return ();
    return grep { $_ ne '.' && $_ ne '..' } readdir $dh;
}

for my $folder (names($root)) {
    my $dir = "$root/$folder";
    next if -l $dir || !-d $dir;
    for my $name (names($dir)) {
        next unless $name =~ /_([a-zA-Z0-9-]+)\.jsonl\z/;
        my $id = $1;
        my $path = "$dir/$name";
        next if -l $path;
        my ($dev, $ino, $mtime) = (stat $path)[0, 1, 9];
        next unless defined $mtime && -f _;
        my $live = $open{"$dev:$ino"};
        next unless $search || $live || $keep->{$id} || $mtime >= $cutoff;
        # Prefer the actual live file if a copy of the session is present.
        next if exists $files{$id} && !$live && ($files{$id}{live} || $files{$id}{mtime} >= $mtime);
        $files{$id} = { path => $path, mtime => $mtime, live => $live };
    }
}

my @history;
my $recent = 0;
for my $id (sort { $files{$b}{mtime} <=> $files{$a}{mtime} || $a cmp $b } keys %files) {
    my $file = $files{$id};
    next if !$search && !$file->{live} && !$keep->{$id} && $recent >= 300;
    open my $fh, '<:raw', $file->{path} or next;
    read($fh, my $data, 16384) or next;
    my ($first, $second) = split /\n/, $data, 3;
    next unless defined $second;
    my ($title, $session) = eval { (decode_json($first), decode_json($second)) };
    next unless ref $title eq 'HASH' && ref $session eq 'HASH';
    ($title, $session) = ($session, $title) if ($title->{type} // '') eq 'session';
    next unless ($session->{type} // '') eq 'session' && ($session->{id} // '') eq $id;
    next unless ($title->{type} // '') eq 'title' && !ref $title->{title} && ($title->{title} // '') =~ /\S/;
    my $live = delete $file->{live};
    $panes{$_} = $id for @{$live // []};
    $recent++ unless $live || $keep->{$id};
    push @history, { %$file, path => decode_utf8($file->{path}), id => $id, title => $title->{title}, cwd => $session->{cwd} };
}
print encode_json({ history => \@history, panes => \%panes });
