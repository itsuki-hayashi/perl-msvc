#!/usr/bin/env perl

use strict;
use warnings;
use English qw(-no_match_vars);
sub SOCKET_POLL_SECONDS ()    { return 0.1; }
sub SOCKET_STARTUP_SECONDS () { return 10; }
our $VERSION = '0.1.0';
use utf8;

use Carp qw(croak);
use threads;
use Thread::Queue;
use File::Spec;
use FindBin;
use Getopt::Long qw(GetOptions);
use HTTP::Tiny;
use IO::Select;
use IO::Socket::SSL;
use LWP::UserAgent;
use Mozilla::CA;

# These certificates and the private key are public, test-only fixtures.
my $fixtures = File::Spec->catdir( $FindBin::Bin, 'fixtures' );
my $ca       = File::Spec->catfile( $fixtures, 'localhost-ca.pem' );
my $cert     = File::Spec->catfile( $fixtures, 'localhost-server.pem' );
my $key      = File::Spec->catfile( $fixtures, 'localhost-server.key' );

GetOptions(
    'ca=s'   => \$ca,
    'cert=s' => \$cert,
    'key=s'  => \$key,
    )
    or die
    "Usage: perl t/verify-https.pl [--ca FILE --cert FILE --key FILE]\n";

for my $file ( $ca, $cert, $key ) {
    if ( !( -f $file ) ) {
        die "Missing TLS test fixture: $file\n";
    }
}

my $mozilla_ca = check_default_ca();

# A local server avoids relying on an external network or a public CA.
my $ready  = Thread::Queue->new();
my $stop   = Thread::Queue->new();
my $server = threads->create( \&serve_https, $ready, $stop, $cert, $key );
my $port   = $ready->dequeue_timed( time() + SOCKET_STARTUP_SECONDS );
if ( !( defined $port && $port =~ /\A\d+\z/xms ) ) {
    $stop->enqueue(1);
    my $reason = defined $port ? $port : 'no response';
    $server->join();
    die "TLS test server did not start: $reason\n";
}

my $url  = "https://127.0.0.1:$port/";
my $body = "perl-msvc-https-ok\n";

# Ignore host proxy settings for this loopback-only probe.
local %ENV = %ENV;
delete @ENV{
    qw(http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY)};

my $client_ok = eval {
    my $tiny_trusted = HTTP::Tiny->new(
        timeout     => 5,
        verify_SSL  => 1,
        SSL_options => { SSL_ca_file => $ca },
    );
    my $tiny_ok = $tiny_trusted->get($url);
    if ( !( $tiny_ok->{success} && $tiny_ok->{content} eq $body ) ) {
        die
            "HTTP::Tiny rejected the trusted certificate: $tiny_ok->{status} $tiny_ok->{reason}\n";
    }

    my $tiny_untrusted = HTTP::Tiny->new(
        timeout     => 5,
        verify_SSL  => 1,
        SSL_options => { SSL_ca_file => $mozilla_ca },
    );
    my $tiny_bad = $tiny_untrusted->get($url);
    if ( $tiny_bad->{success} ) {
        die "HTTP::Tiny accepted a certificate outside Mozilla::CA\n";
    }

    my $lwp_trusted = LWP::UserAgent->new(
        timeout  => 5,
        ssl_opts => { verify_hostname => 1, SSL_ca_file => $ca },
    );
    my $lwp_ok = $lwp_trusted->get($url);
    if ( !( $lwp_ok->is_success && $lwp_ok->decoded_content eq $body ) ) {
        die 'LWP rejected the trusted certificate: '
            . $lwp_ok->status_line . "\n";
    }

    my $lwp_untrusted = LWP::UserAgent->new(
        timeout  => 5,
        ssl_opts => { verify_hostname => 1, SSL_ca_file => $mozilla_ca },
    );
    my $lwp_bad = $lwp_untrusted->get($url);
    if ( $lwp_bad->is_success ) {
        die "LWP accepted a certificate outside Mozilla::CA\n";
    }
    1;
};
my $client_error
    = $client_ok
    ? undef
    : ( $EVAL_ERROR || "Unknown HTTPS client failure\n" );

$stop->enqueue(1);
my $server_error = $server->join();
if ($client_error) {
    croak $client_error;
}
if ($server_error) {
    die "TLS test server failed: $server_error\n";
}

print
    "HTTP::Tiny and LWP accepted a trusted local TLS certificate and rejected an untrusted one\n"
    or croak 'Cannot print: ' . $OS_ERROR;

sub check_default_ca {
    my $bundle_file = Mozilla::CA::SSL_ca_file();
    if ( !( defined $bundle_file && -f $bundle_file ) ) {
        die "Mozilla::CA did not provide a CA file\n";
    }
    my %default_ca   = IO::Socket::SSL::default_ca();
    my $default_file = $default_ca{SSL_ca_file};
    if (!(     defined $default_file
            && -s $default_file
            && lc( File::Spec->canonpath($default_file) ) eq
            lc( File::Spec->canonpath($bundle_file) )
        )
        )
    {
        die "Default TLS trust does not use bundled Mozilla::CA\n";
    }
    return $bundle_file;
}

sub serve_https {
    my ( $ready_queue, $stop_queue, $server_cert, $server_key ) = @ARG;
    my $listener = IO::Socket::SSL->new(
        LocalAddr     => '127.0.0.1',
        LocalPort     => 0,
        Listen        => 8,
        ReuseAddr     => 1,
        SSL_server    => 1,
        SSL_cert_file => $server_cert,
        SSL_key_file  => $server_key,
    );
    if ( !($listener) ) {
        $ready_queue->enqueue( IO::Socket::SSL->errstr );
        return 'Unable to create TLS listener';
    }

    $ready_queue->enqueue( $listener->sockport() );
    my $selector      = IO::Select->new($listener);
    my $response_body = "perl-msvc-https-ok\n";
    my $reply
        = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n"
        . 'Content-Length: '
        . length($response_body)
        . "\r\nConnection: close\r\n\r\n"
        . $response_body;

    while ( !defined $stop_queue->dequeue_nb() ) {
        if ( !( $selector->can_read(SOCKET_POLL_SECONDS) ) ) { next; }
        my $client = $listener->accept();
        if ( !($client) ) {
            next;
        }    # Expected when a client rejects the certificate.

        my $request = <$client>;
        if ( !( defined $request ) ) {
            close $client or croak 'Cannot close file: ' . $OS_ERROR;
            next;
        }
        while ( my $line = <$client> ) {
            if ( $line =~ /\A\r?\n\z/xms ) { last; }
        }
        print {$client} $reply
            or return "Unable to send local HTTPS response: $OS_ERROR"
            or croak 'Cannot print: ' . $OS_ERROR;
        close $client
            or return "Unable to close local HTTPS response: $OS_ERROR"
            or croak 'Cannot close file: ' . $OS_ERROR;
    }

    close $listener
        or return "Unable to close local TLS listener: $OS_ERROR"
        or croak 'Cannot close file: ' . $OS_ERROR;
    return q{};
}
