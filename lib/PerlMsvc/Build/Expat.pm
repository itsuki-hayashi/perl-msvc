package PerlMsvc::Build::Expat;

use strict;
use warnings;
use English qw(-no_match_vars);
sub SHA256_BITS () { return 256; }
our $VERSION = '0.1.0';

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
    my (%arg) = @ARG;
    for my $key (qw(root out stage run)) {
        if ( !( defined $arg{$key} ) ) {
            croak "Missing $key for Expat preparation";
        }
    }
    if ( !( ref $arg{run} eq 'CODE' ) ) {
        croak 'run must be a code reference';
    }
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
        my $path = File::Spec->catfile( $prefix, split m{/}xms, $file );
        if ( !( -s $path ) ) {
            croak "Missing Expat file $path";
        }
    }
    my $licenses
        = File::Spec->catdir( $arg{stage}, 'licenses', 'native', 'expat' );
    make_path($licenses);
    copy(
        File::Spec->catfile( $prefix,   'COPYING.txt' ),
        File::Spec->catfile( $licenses, 'COPYING.txt' )
    ) or croak "Cannot stage Expat license: $OS_ERROR";
    return $prefix;
}

sub build_options {
    my (%arg)  = @ARG;
    my $prefix = $arg{prefix} // croak 'Missing Expat prefix';
    my $lib    = File::Spec->catdir( $prefix, 'lib' );
    my $inc    = File::Spec->catdir( $prefix, 'include' );
    for my $file (qw(lib/libexpat.dll lib/libexpat.lib include/expat.h)) {
        if ( !( -s File::Spec->catfile( $prefix, split m{/}xms, $file ) ) ) {
            croak "Missing Expat build file $file";
        }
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
    my (%arg) = @ARG;
    for my $key (qw(stage prefix)) {
        if ( !( defined $arg{$key} ) ) {
            croak "Missing $key for Expat bundling";
        }
    }
    my @xs;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                if ( !( -f $File::Find::name ) ) {
                    return;
                }
                if ( $File::Find::name
                    =~ m{[\\/]auto[\\/]XML[\\/]Parser[\\/]Expat[\\/]Expat[.]dll\z}ixms
                    )
                {
                    push @xs, $File::Find::name;
                }
            }
        },
        $arg{stage}
    );
    if ( !( @xs == 1 ) ) {
        croak 'Expected one XML::Parser::Expat XS DLL, found ' . scalar @xs;
    }
    my $source = File::Spec->catfile( $arg{prefix}, 'lib', 'libexpat.dll' );
    my $dest   = File::Spec->catfile( dirname( $xs[0] ), 'libexpat.dll' );
    copy( $source, $dest ) or croak "Cannot copy $source to $dest: $OS_ERROR";
    return $dest;
}

sub _read_entry {
    my ($path) = @ARG;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $body = <$fh>;
    close $fh or croak "Cannot close $path: $OS_ERROR";
    my $lock = eval { decode_json($body) }
        or croak "Invalid native lock $path: $EVAL_ERROR";
    if ( !( ref $lock->{libraries} eq 'ARRAY' ) ) {
        croak 'Native lock needs a libraries array';
    }
    my @entries
        = grep { ref $ARG eq 'HASH' && ( $ARG->{id} // q{} ) eq 'expat' }
        @{ $lock->{libraries} };
    if ( !( @entries == 1 ) ) {
        croak 'Native lock needs exactly one Expat entry';
    }
    my $entry = $entries[0];

    for my $key (qw(id version archive architecture provider sha256 url)) {
        if ( !( defined $entry->{$key} ) ) {
            croak "Missing $key in Expat lock";
        }
    }
    if ( !( $entry->{architecture} eq 'x64' ) ) {
        croak 'Wrong Expat architecture';
    }
    if (
        !( $entry->{archive} =~ /\A[[:alnum:]][[:alnum:]_.+-]*[.]zip\z/xms ) )
    {
        croak 'Unsafe Expat archive name';
    }
    if ( !( $entry->{sha256} =~ /\A[[:xdigit:]]{64}\z/xms ) ) {
        croak 'Invalid Expat SHA-256';
    }
    my $url_prefix
        = 'https://github.com/libexpat/libexpat/releases/download/';
    if ( !( index( $entry->{url}, $url_prefix ) == 0 ) ) {
        croak 'Invalid Expat URL';
    }
    my $url_tail = substr $entry->{url}, length $url_prefix;
    if ( !( $url_tail =~ m{\A[^/]+/\Q$entry->{archive}\E\z}xms ) ) {
        croak 'Invalid Expat URL';
    }
    return $entry;
}

sub _cached_archive {
    my ( $entry, $cache, $arg ) = @ARG;
    my $archive = File::Spec->catfile( $cache, $entry->{archive} );
    if ( -f $archive ) {
        _check_hash( $archive, $entry->{sha256} );
        return $archive;
    }
    my $temp = "$archive.$PID";
    if ( -e $temp ) {
        unlink $temp;
    }
    my $script
        = q{$}
        . q{ErrorActionPreference = 'Stop'; } . q{$}
        . q{ProgressPreference = 'SilentlyContinue'; }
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
        rename $temp, $archive or croak "Cannot cache $archive: $OS_ERROR";
    } or do {
        my $error = $EVAL_ERROR;
        if ( -f $temp ) {
            unlink $temp;
        }
        croak $error;
    };
    return $archive;
}

sub _check_hash {
    my ( $path, $wanted ) = @ARG;
    open my $fh, '<:raw', $path or croak "Cannot read $path: $OS_ERROR";
    my $got = Digest::SHA->new(SHA256_BITS)->addfile($fh)->hexdigest;
    close $fh or croak "Cannot close $path: $OS_ERROR";
    if ( !( $got eq $wanted ) ) {
        croak "SHA-256 mismatch for $path: expected $wanted, got $got";
    }
    return;
}

sub _ps_quote {
    my ($value) = @ARG;
    $value =~ s/'/''/gxms;
    return "'$value'";
}

sub _extract_files {
    my ( $archive, $prefix ) = @ARG;
    my %required = %FILES;
    my $reader   = IO::Uncompress::Unzip->new($archive)
        or croak "Cannot open $archive: $UnzipError";
    while (1) {
        my $name = $reader->getHeaderInfo->{Name};
        if ( $name
            =~ m{(?:\A[/\\]|\A[[:alpha:]]:|\\|(?:\A|/)[.][.](?:/|\z))}xms )
        {
            croak "Unsafe ZIP entry $name in $archive";
        }
        if ( exists $required{$name} ) {
            my $path = File::Spec->catfile( $prefix, split m{/}xms,
                $required{$name} );
            make_path( dirname($path) );
            my $content = q{};
            while (1) {
                my $data;
                my $size = $reader->read($data);
                if ( $size < 0 ) {
                    croak "ZIP read error in $archive: $UnzipError";
                }
                if ( $size == 0 ) { last; }
                $content .= $data;
            }
            open my $fh, '>:raw', $path
                or croak "Cannot create $path: $OS_ERROR";
            print {$fh} $content or croak "Cannot write $path: $OS_ERROR";
            close $fh            or croak "Cannot close $path: $OS_ERROR";
            delete $required{$name};
        }
        if ( !( $reader->nextStream() ) ) { last; }
    }
    if (%required) {
        croak 'Missing Expat files: ' . join q{, }, sort keys %required;
    }
    return;
}

sub _remove_owned_tree {
    my ( $tree, $work ) = @ARG;
    if ( !( -d $tree ) ) {
        return;
    }
    my $work_path = abs_path($work);
    my $tree_path = abs_path($tree);
    if ( !( defined $work_path && defined $tree_path ) ) {
        croak "Cannot resolve Expat work directory $tree";
    }
    $work_path =~ tr{\\}{/};
    $tree_path =~ tr{\\}{/};
    if ( !( index( lc $tree_path, lc( $work_path . q{/} ) ) == 0 ) ) {
        croak "Refusing to remove path outside native work directory: $tree";
    }
    remove_tree($tree);
    if ( -e $tree ) {
        croak "Cannot remove $tree";
    }
    return;
}

1;
