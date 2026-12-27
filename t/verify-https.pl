#!/usr/bin/env perl

use strict;
use warnings;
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
    die "Missing TLS test fixture: $file\n" unless -f $file;
}

my $mozilla_ca = check_default_ca();

# A local server avoids relying on an external network or a public CA.
my $ready  = Thread::Queue->new();
my $stop   = Thread::Queue->new();
my $server = threads->create( \&serve_https, $ready, $stop, $cert, $key );
my $port   = $ready->dequeue_timed( time() + 10 );
unless ( defined $port && $port =~ /\A\d+\z/x ) {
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
    die
        "HTTP::Tiny rejected the trusted certificate: $tiny_ok->{status} $tiny_ok->{reason}\n"
        unless $tiny_ok->{success} && $tiny_ok->{content} eq $body;

    my $tiny_untrusted = HTTP::Tiny->new(
        timeout     => 5,
        verify_SSL  => 1,
        SSL_options => { SSL_ca_file => $mozilla_ca },
    );
    my $tiny_bad = $tiny_untrusted->get($url);
    die "HTTP::Tiny accepted a certificate outside Mozilla::CA\n"
        if $tiny_bad->{success};

    my $lwp_trusted = LWP::UserAgent->new(
        timeout  => 5,
        ssl_opts => { verify_hostname => 1, SSL_ca_file => $ca },
    );
    my $lwp_ok = $lwp_trusted->get($url);
    die "LWP rejected the trusted certificate: "
        . $lwp_ok->status_line . "\n"
        unless $lwp_ok->is_success && $lwp_ok->decoded_content eq $body;

    my $lwp_untrusted = LWP::UserAgent->new(
        timeout  => 5,
        ssl_opts => { verify_hostname => 1, SSL_ca_file => $mozilla_ca },
    );
    my $lwp_bad = $lwp_untrusted->get($url);
    die "LWP accepted a certificate outside Mozilla::CA\n"
        if $lwp_bad->is_success;
    1;
};
my $client_error
    = $client_ok ? undef : ( $@ || "Unknown HTTPS client failure\n" );

$stop->enqueue(1);
my $server_error = $server->join();
croak $client_error                           if $client_error;
die "TLS test server failed: $server_error\n" if $server_error;

print
    "HTTP::Tiny and LWP accepted a trusted local TLS certificate and rejected an untrusted one\n";

sub check_default_ca {
    my $bundle_file = Mozilla::CA::SSL_ca_file();
    die "Mozilla::CA did not provide a CA file\n"
        unless defined $bundle_file && -f $bundle_file;
    my %default_ca   = IO::Socket::SSL::default_ca();
    my $default_file = $default_ca{SSL_ca_file};
    die "Default TLS trust does not use bundled Mozilla::CA\n"
        unless defined $default_file
        && -s $default_file
        && lc( File::Spec->canonpath($default_file) ) eq
        lc( File::Spec->canonpath($bundle_file) );
    return $bundle_file;
}

sub serve_https {
    my ( $ready_queue, $stop_queue, $server_cert, $server_key ) = @_;
    my $listener = IO::Socket::SSL->new(
        LocalAddr     => '127.0.0.1',
        LocalPort     => 0,
        Listen        => 8,
        ReuseAddr     => 1,
        SSL_server    => 1,
        SSL_cert_file => $server_cert,
        SSL_key_file  => $server_key,
    );
    unless ($listener) {
        $ready_queue->enqueue( IO::Socket::SSL->errstr );
        return 'Unable to create TLS listener';
    }

    $ready_queue->enqueue( $listener->sockport() );
    my $selector      = IO::Select->new($listener);
    my $response_body = "perl-msvc-https-ok\n";
    my $reply
        = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n"
        . "Content-Length: "
        . length($response_body)
        . "\r\nConnection: close\r\n\r\n"
        . $response_body;

    while ( !defined $stop_queue->dequeue_nb() ) {
        next unless $selector->can_read(0.1);
        my $client = $listener->accept();
        next unless $client; # Expected when a client rejects the certificate.

        my $request = <$client>;
        unless ( defined $request ) {
            close $client;
            next;
        }
        while ( my $line = <$client> ) {
            last if $line =~ /\A\r?\n\z/x;
        }
        print {$client} $reply
            or return "Unable to send local HTTPS response: $!";
        close $client or return "Unable to close local HTTPS response: $!";
    }

    close $listener or return "Unable to close local TLS listener: $!";
    return q{};
}
