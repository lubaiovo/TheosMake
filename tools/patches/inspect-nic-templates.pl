use strict;
use warnings;
use JSON::PP;
use Digest::SHA qw(sha256_hex);
use File::Spec;
use NIC::Formats::NICTar;
use Compress::Zlib qw(compress uncompress crc32);

die "This check requires native Windows Perl.\n" if $^O ne "MSWin32";
if (@ARGV && $ARGV[0] eq '--build-binary-fixture') {
    shift @ARGV;
    my $destination = shift @ARGV;
    die "Expected one new private archive path.\n" if !defined($destination) || @ARGV || -e $destination;
    my $chunk = sub {
        my ($type, $data) = @_;
        return pack('N', length($data)).$type.$data.pack('N', crc32($type.$data));
    };
    # A real one-pixel RGBA PNG, including its mandatory CR/LF signature.
    my $raw = "\0\x12\x34\x56\x78";
    my $compressed = compress($raw);
    die "PNG compressor failed.\n" if !defined($compressed) || uncompress($compressed) ne $raw;
    my $png = "\x89PNG\r\n\x1a\n"
        .$chunk->('IHDR', pack('NNCCCCC', 1, 1, 8, 6, 0, 0, 0))
        .$chunk->('IDAT', $compressed).$chunk->('IEND', '');
    my $binary = pack('C*', 0, 10, 13, 10, 26, 127, 128, 255)
        ."line-one\nline-two\r\nend\0".pack('C*', 0..255);
    my $tar = Archive::Tar->new();
    $tar->add_data('NIC/', '', {type => '5', mode => 0755});
    $tar->add_data('Resources/', '', {type => '5', mode => 0755});
    $tar->add_data('NIC/control', "name \"test/native_binary_fixture\"\n", {mode => 0644});
    $tar->add_data('Makefile', 'include $(THEOS)/makefiles/common.mk'."\n".'# @@PROJECTNAME@@'."\n", {mode => 0644});
    $tar->add_data('control', 'Package: @@PACKAGENAME@@'."\n".'Name: @@PROJECTNAME@@'."\n".'Maintainer: @@USER@@'."\n", {mode => 0644});
    my @files;
    for my $pair (['Resources/real-pixel.png', $png], ['Resources/mixed-newlines.bin', $binary]) {
        $tar->add_data($pair->[0], $pair->[1], {mode => 0644});
        push(@files, {path => $pair->[0], bytes => length($pair->[1]), sha256 => uc(sha256_hex($pair->[1]))});
    }
    $tar->write($destination) or die "Cannot write private NIC archive.\n";
    print JSON::PP->new->canonical->pretty->encode({archive => $destination,
        pngIsGeneratedOnePixelRGBA => JSON::PP::true, includesCRLFAndBareLFAndNUL => JSON::PP::true, files => \@files});
    exit 0;
}
my $directory = shift @ARGV;
opendir(my $entries, $directory) or die "Cannot read template directory: $!\n";
my @paths = sort map { File::Spec->catfile($directory, $_) }
    grep { /\.nic\.tar\z/ && -f File::Spec->catfile($directory, $_) } readdir($entries);
closedir($entries);
my @templates;
for my $path (@paths) {
    open(my $fh, "<", $path) or die "Cannot read $path: $!\n";
    binmode($fh);
    my $nic = NIC::Formats::NICTar->new($fh, $path);
    close($fh);
    die "Invalid NIC archive: $path\n" if !$nic;
    my @images = map {
        my $name = $_->full_path;
        $name =~ s{^\./}{};
        my $bytes = length($_->get_content);
        {path => $name, bytes => $bytes, archiveDeclaredBytes => 0+$_->size,
            emptyPlaceholder => ($bytes == 0 ? JSON::PP::true : JSON::PP::false),
            sha256 => uc(sha256_hex($_->get_content))}
    } grep { $_->is_file && $_->full_path =~ /\.png\z/i } $nic->{_TAR}->get_files();
    push(@templates, {path => $path, name => $nic->name, images => \@images});
}
print JSON::PP->new->canonical->pretty->encode({perlOS => $^O, templates => \@templates});
