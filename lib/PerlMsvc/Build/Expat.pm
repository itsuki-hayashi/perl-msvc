package PerlMsvc::Build::Expat;

use strict;
use warnings;

use Carp                  qw(croak);
use Cwd                   qw(abs_path);
use Digest::SHA           ();
use Encode                qw(encode);
use Exporter              qw(import);
use File::Basename        qw(dirname);
use File::Copy            qw(copy);
use File::Find            qw(find);
use File::Path            qw(make_path remove_tree);
use File::Spec            ();
use IO::Uncompress::Unzip qw($UnzipError);
use JSON::PP              qw(decode_json);
use MIME::Base64          qw(encode_base64);

our @EXPORT_OK = qw(prepare_expat build_options bundle_dll);

my %FILES = (
    'Bin/libexpat.dll'            => 'lib/libexpat.dll',
    'Bin/libexpat.lib'            => 'lib/libexpat.lib',
    'Source/lib/expat.h'          => 'include/expat.h',
    'Source/lib/expat_external.h' => 'include/expat_external.h',
    'COPYING.txt'                 => 'COPYING.txt',
);

sub prepare_expat {
    my (%arg) = @_;
    for my $key (qw(root out stage run)) {
        croak "Missing $key for Expat preparation" unless defined $arg{$key};
    }
    croak 'run must be a code reference' unless ref $arg{run} eq 'CODE';
    my $lock_file = File::Spec->catfile( $arg{root}, 'native-lock.json' );
    my $entry     = _read_entry($lock_file);
    my $cache     = File::Spec->catdir( $arg{out}, 'native-cache' );
    my $work      = File::Spec->catdir( $arg{out}, 'work', 'native' );
    my $prefix    = File::Spec->catdir( $work,     'expat' );
    make_path( $cache, $work );
    my $archive = _cached_archive( $entry, $cache, \%arg );
    _remove_owned_tree( $prefix, $work );
    make_path($prefix);
    _extract_files( $archive, $prefix );

    for my $file ( values %FILES ) {
        my $path = File::Spec->catfile( $prefix, split m{/}x, $file );
        croak "Missing Expat file $path" unless -s $path;
    }
    my $licenses
        = File::Spec->catdir( $arg{stage}, 'licenses', 'native', 'expat' );
    make_path($licenses);
    copy(
        File::Spec->catfile( $prefix,   'COPYING.txt' ),
        File::Spec->catfile( $licenses, 'COPYING.txt' )
    ) or croak "Cannot stage Expat license: $!";
    return $prefix;
}

sub build_options {
    my (%arg)  = @_;
    my $prefix = $arg{prefix} // croak 'Missing Expat prefix';
    my $lib    = File::Spec->catdir( $prefix, 'lib' );
    my $inc    = File::Spec->catdir( $prefix, 'include' );
    for my $file (qw(lib/libexpat.dll lib/libexpat.lib include/expat.h)) {
        croak "Missing Expat build file $file"
            unless -s File::Spec->catfile( $prefix, split m{/}x, $file );
    }
    return {
        env => {
            EXPATLIBPATH             => $lib,
            EXPATINCPATH             => $inc,
            XML_PARSER_EXPAT_LIBNAME => 'libexpat',
        },
        makefile_args => [],
    };
}

sub bundle_dll {
    my (%arg) = @_;
    for my $key (qw(stage prefix)) {
        croak "Missing $key for Expat bundling" unless defined $arg{$key};
    }
    my @xs;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                return unless -f $File::Find::name;
                push @xs, $File::Find::name
                    if $File::Find::name
                    =~ m{[\\/]auto[\\/]XML[\\/]Parser[\\/]Expat[\\/]Expat\.dll\z}ix;
            }
        },
        $arg{stage}
    );
    croak 'Expected one XML::Parser::Expat XS DLL, found ' . scalar @xs
        unless @xs == 1;
    my $source = File::Spec->catfile( $arg{prefix}, 'lib', 'libexpat.dll' );
    my $dest   = File::Spec->catfile( dirname( $xs[0] ), 'libexpat.dll' );
    copy( $source, $dest ) or croak "Cannot copy $source to $dest: $!";
    return $dest;
}

sub _read_entry {
    my ($path) = @_;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $!";
    local $/ = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $path: $!";
    my $lock = eval { decode_json($body) }
        or croak "Invalid native lock $path: $@";
    croak 'Native lock needs a libraries array'
        unless ref $lock->{libraries} eq 'ARRAY';
    my @entries = grep { ref $_ eq 'HASH' && ( $_->{id} // q{} ) eq 'expat' }
        @{ $lock->{libraries} };
    croak 'Native lock needs exactly one Expat entry' unless @entries == 1;
    my $entry = $entries[0];

    for my $key (qw(id version archive architecture provider sha256 url)) {
        croak "Missing $key in Expat lock" unless defined $entry->{$key};
    }
    croak 'Wrong Expat architecture'
        unless $entry->{architecture} eq 'x64';
    croak 'Unsafe Expat archive name'
        unless $entry->{archive} =~ /\A[A-Za-z0-9][A-Za-z0-9_.+-]*\.zip\z/x;
    croak 'Invalid Expat SHA-256'
        unless $entry->{sha256} =~ /\A[0-9a-f]{64}\z/x;
    my $url_prefix
        = 'https://github.com/libexpat/libexpat/releases/download/';
    croak 'Invalid Expat URL'
        unless index( $entry->{url}, $url_prefix ) == 0;
    my $url_tail = substr $entry->{url}, length $url_prefix;
    croak 'Invalid Expat URL'
        unless $url_tail =~ m{\A[^/]+/\Q$entry->{archive}\E\z}x;
    return $entry;
}

sub _cached_archive {
    my ( $entry, $cache, $arg ) = @_;
    my $archive = File::Spec->catfile( $cache, $entry->{archive} );
    if ( -f $archive ) {
        _check_hash( $archive, $entry->{sha256} );
        return $archive;
    }
    my $temp = "$archive.$$";
    unlink $temp if -e $temp;
    my $script
        = "\$ErrorActionPreference = 'Stop'; \$ProgressPreference = 'SilentlyContinue'; "
        . 'Invoke-WebRequest -UseBasicParsing -Uri '
        . _ps_quote( $entry->{url} )
        . ' -OutFile '
        . _ps_quote($temp);
    my $encoded = encode_base64( encode( 'UTF-16LE', $script ), q{} );
    eval {
        $arg->{run}->(
            $arg->{root}, 'powershell.exe', '-NoProfile', '-NonInteractive',
            '-EncodedCommand', $encoded
        );
        _check_hash( $temp, $entry->{sha256} );
        rename $temp, $archive or croak "Cannot cache $archive: $!";
    } or do {
        my $error = $@;
        unlink $temp if -f $temp;
        croak $error;
    };
    return $archive;
}

sub _check_hash {
    my ( $path, $wanted ) = @_;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $!";
    my $got = Digest::SHA->new(256)->addfile($fh)->hexdigest;
    close $fh or croak "Cannot close $path: $!";
    croak "SHA-256 mismatch for $path: expected $wanted, got $got"
        unless $got eq $wanted;
    return;
}

sub _ps_quote {
    my ($value) = @_;
    $value =~ s/'/''/gx;
    return "'$value'";
}

sub _extract_files {
    my ( $archive, $prefix ) = @_;
    my %required = %FILES;
    my $reader   = IO::Uncompress::Unzip->new($archive)
        or croak "Cannot open $archive: $UnzipError";
    for ( ;; ) {
        my $name = $reader->getHeaderInfo->{Name};
        croak "Unsafe ZIP entry $name in $archive"
            if $name =~ m{(?:\A[/\\]|\A[A-Za-z]:|\\|(?:\A|/)\.\.(?:/|\z))}x;
        if ( exists $required{$name} ) {
            my $path = File::Spec->catfile( $prefix,
                split m{/}x, $required{$name} );
            make_path( dirname($path) );
            my $content = q{};
            while (1) {
                my $data;
                my $size = $reader->read($data);
                croak "ZIP read error in $archive: $UnzipError"
                    if $size < 0;
                last if $size == 0;
                $content .= $data;
            }
            open my $fh, '>:raw', $path
                or croak "Cannot create $path: $!";
            print {$fh} $content or croak "Cannot write $path: $!";
            close $fh            or croak "Cannot close $path: $!";
            delete $required{$name};
        }
        last unless $reader->nextStream();
    }
    croak 'Missing Expat files: ' . join( ', ', sort keys %required )
        if %required;
    return;
}

sub _remove_owned_tree {
    my ( $tree, $work ) = @_;
    return unless -d $tree;
    my $work_path = abs_path($work);
    my $tree_path = abs_path($tree);
    croak "Cannot resolve Expat work directory $tree"
        unless defined $work_path && defined $tree_path;
    $work_path =~ tr{\\}{/};
    $tree_path =~ tr{\\}{/};
    croak "Refusing to remove path outside native work directory: $tree"
        unless index( lc $tree_path, lc( $work_path . '/' ) ) == 0;
    remove_tree($tree);
    croak "Cannot remove $tree" if -e $tree;
    return;
}

1;
