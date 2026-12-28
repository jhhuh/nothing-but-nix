# Nothing but Nix

#[1307][edolstra] in NixOS/nix — Eelco Dolstra, December 8, 2020 <!--
/* -->

> Nix is not a general purpose language and being able to handle binary data
> is not a use case for which it was designed.

[edolstra]: https://github.com/NixOS/nix/issues/1307#issuecomment-740703394

A tiny x86-64 assembler and ELF writer in a single Nix file. The default
program prints `Nothing but Nix` and exits. Its entire executable fits in
170 bytes, including the ELF header, program header, and final newline.

## Run it

Use x86-64 Linux with `nix-command` and `flakes` enabled. This flake has no
inputs. It builds offline without nixpkgs, a shell, a compiler, or a linker.

```sh
nix run .                      # Nothing but Nix
nix run .#answer || echo "$?"  # 6 × 7, returned as exit status 42
nix flake check                # check the encoding and build both programs
```

## Read the whole executable

```sh
nix build .
readelf -h -l result/bin/nothing-but-nix
xxd -g 1 result/bin/nothing-but-nix
```

```text
00000000: 7f 45 4c 46 02 01 01 00 00 00 00 00 00 00 00 00  .ELF............
00000010: 02 00 3e 00 01 00 00 00 78 00 40 00 00 00 00 00  ..>.....x.@.....
00000020: 40 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00  @...............
00000030: 00 00 00 00 40 00 38 00 01 00 00 00 00 00 00 00  ....@.8.........
00000040: 01 00 00 00 05 00 00 00 00 00 00 00 00 00 00 00  ................
00000050: 00 00 40 00 00 00 00 00 00 00 40 00 00 00 00 00  ..@.......@.....
00000060: aa 00 00 00 00 00 00 00 aa 00 00 00 00 00 00 00  ................
00000070: 00 10 00 00 00 00 00 00 b8 01 00 00 00 bf 01 00  ................
00000080: 00 00 be 9a 00 40 00 ba 10 00 00 00 0f 05 bf 00  .....@..........
00000090: 00 00 00 b8 3c 00 00 00 0f 05 4e 6f 74 68 69 6e  ....<.....Nothin
000000a0: 67 20 62 75 74 20 4e 69 78 0a                    g but Nix.
```

| File offset | Bytes | Contents                            |
|-------------|------:|-------------------------------------|
| 0x00        |    64 | ELF header, entry point 0x400078    |
| 0x40        |    56 | Program header for one RX segment   |
| 0x78        |    34 | Machine code for write and exit     |
| 0x9a        |    16 | The message, including its newline  |

## How does the code know where the message starts?

At offset 0x82, `be 9a 00 40 00` loads 0x40009a into ESI. Follow that
address back to the file by subtracting the load address, 0x400000.
At offset 0x9a you'll find `4e 6f 74`, the first three letters of "Nothing".

The Nix expression for that instruction is `mov esi address`. The address
depends on the length of the code, which includes the instruction itself.
The key is that `le 4 address` always has four elements. Nix can count them
before evaluating any of them, so it can compute the address in one
recursive definition. The ELF header gets its own size the same way.

Try a shorter message at evaluation time. The code stays 34 bytes long.

```sh
nix eval --json .#lib.hello.image --apply builtins.length                 # 170
nix eval --json .#lib.say --apply 'say: (say "Nix\n").segment.p_filesz'  # 158
```

## From bytes to an executable

Nix strings cannot contain a NUL byte, and `builtins.toFile` writes a
non-executable file. The tar header records the mode, and Base64 lets
Nix carry the entire archive as text.

1. `archive` builds a tar file as a list of integers. For the default
   program, it contains one file named `x/nothing-but-nix` with mode 0755.
2. `envelope` wraps the tar in the text format used by `uuencode -m`.
   `builtins.toFile` writes this text directly to the Nix store.
3. Nix's internal `builtin:unpack-channel` builder uses libarchive to decode
   the Base64 and extract the tar. It renames the top directory to `bin`.

The 0644 in the `begin-base64` line describes the archive. The 0755 in the
tar header makes the program executable. No shell or external utility runs
during the build. The inspection commands above are optional.

Tested with Nix 2.36.1 on x86-64 Linux. The build depends on an internal
Nix builder and libarchive's support for the `begin-base64` format.
These commands check both packages, force a rebuild with an empty sandbox
path list, and show the entire build graph.

```sh
nix flake check --offline --option sandbox-paths ''
nix build --offline --option sandbox-paths '' --rebuild --no-link .#default .#answer
nix derivation show --recursive .#default .#answer
```

## Acknowledgments

With thanks to Astra 6.3.

## Source

When `README.md` is a symlink to `flake.nix`, this page is the flake itself.
The next line closes the Nix comment and opens a Markdown code block that
runs to the end of the file.

```nix */
{
  description = "Nothing but Nix — an ELF64 writer and a tiny x86-64 assembler";

  outputs = { self }:
    let
      inherit (builtins) bitAnd concatLists concatMap concatStringsSep div elemAt
        foldl' genList isInt length listToAttrs map stringLength substring;
      repeat = n: x: genList (_: x) n;
      zeros = n: repeat n 0;
      pow = b: n: if n == 0 then 1 else b * pow b (n - 1);
      mod = a: b: a - (div a b) * b;
      sum = foldl' (a: b: a + b) 0;

      # Byte lists can contain zeros. Nix strings cannot.
      # The range check stays inside the lambda, so length (le n x) can
      # be computed without forcing x. This is what ties the knot below.
      le = n: x: genList (i:
        assert isInt x && x >= 0 && (n == 8 || x < pow 256 n);
        bitAnd 255 (div x (pow 256 i))
      ) n;

      alphabet = " !\"#$%&'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~";
      ord = listToAttrs (genList (i: {
        name = substring i 1 alphabet;
        value = i + 32;
      }) 95) // { "\n" = 10; "\t" = 9; "\r" = 13; };
      ascii = s: genList (i:
        ord.${substring i 1 s} or (throw "Expected printable ASCII, tab, CR or LF")
      ) (stringLength s);

      # Field order belongs to the format, independently of Nix attribute order.
      field = name: encode: { inherit name encode; };
      half = name: field name (le 2);
      word = name: field name (le 4);
      wide = name: field name (le 8);
      pack = layout: record: concatMap (f: f.encode record.${f.name}) layout;

      Elf64_Ehdr = [
        (field "e_ident" (xs: assert length xs == 16; xs))
        (half "e_type") (half "e_machine") (word "e_version")
        (wide "e_entry") (wide "e_phoff") (wide "e_shoff")
        (word "e_flags") (half "e_ehsize") (half "e_phentsize")
        (half "e_phnum") (half "e_shentsize") (half "e_shnum")
        (half "e_shstrndx")
      ];
      Elf64_Phdr = [
        (word "p_type") (word "p_flags") (wide "p_offset")
        (wide "p_vaddr") (wide "p_paddr") (wide "p_filesz")
        (wide "p_memsz") (wide "p_align")
      ];

      # One read/execute load segment. No interpreter, sections or relocations.
      # assemble receives the eventual addresses of the code and its literal.
      elf64 = { assemble, literal ? [], base ? 4194304 }:
        assert mod base 4096 == 0;
        let
          header = {
            e_ident = [ 127 ] ++ ascii "ELF" ++ [ 2 1 1 ] ++ zeros 9;
            e_type = 2;         # ET_EXEC
            e_machine = 62;     # EM_X86_64
            e_version = 1;
            e_entry = entry;
            e_phoff = length ehdr;
            e_shoff = 0;
            e_flags = 0;
            e_ehsize = length ehdr;
            e_phentsize = length phdr;
            e_phnum = 1;
            e_shentsize = 0;
            e_shnum = 0;
            e_shstrndx = 0;
          };
          segment = {
            p_type = 1;         # PT_LOAD
            p_flags = 5;        # PF_R | PF_X
            p_offset = 0;
            p_vaddr = base;
            p_paddr = base;
            p_filesz = length image;
            p_memsz = length image;
            p_align = 4096;
          };
          ehdr = pack Elf64_Ehdr header;
          phdr = pack Elf64_Phdr segment;
          entry = base + length ehdr + length phdr;
          address = entry + length code;
          code = concatLists (assemble { inherit entry address; size = length literal; });
          image = ehdr ++ phdr ++ code ++ literal;
        in { inherit header segment ehdr phdr entry address code literal image; };

      # Just enough x86-64 for two small Linux programs.
      x86 = rec {
        eax = 0; edx = 2; esi = 6; edi = 7;
        mov = reg: value: assert reg >= 0 && reg < 8; [ (184 + reg) ] ++ le 4 value;
        mulSmall = reg: n: assert reg >= 0 && reg < 8 && n >= 0 && n <= 127;
          [ 107 (192 + 9 * reg) n ];
        syscall = [ 15 5 ];
        exit = [ (mov eax 60) syscall ];
      };

      say = message: elf64 {
        literal = ascii message;
        assemble = { address, size, ... }: with x86; [
          (mov eax 1)        # write
          (mov edi 1)        # stdout
          (mov esi address)  # forward reference to the literal
          (mov edx size)
          syscall
          (mov edi 0)
        ] ++ exit;
      };
      hello = say "Nothing but Nix\n";
      answer = elf64 {
        assemble = _: with x86; [ (mov edi 6) (mulSmall edi 7) ] ++ exit;
      };

      # A one-file V7 tar supplies the executable bit. The archive header is
      # just another binary record. Its checksum treats eight bytes as spaces.
      oct = width: value: genList (i:
        assert isInt value && value >= 0 && value < pow 8 width;
        48 + mod (div value (pow 8 (width - 1 - i))) 8
      ) width;
      archive = name: bytes:
        let
          path = ascii ("x/" + name);
          prefix = path ++ zeros (100 - length path)
            ++ ascii "0000755" ++ [ 0 ]      # file mode
            ++ (oct 7 0) ++ [ 0 ]            # uid
            ++ (oct 7 0) ++ [ 0 ]            # gid
            ++ (oct 11 (length bytes)) ++ [ 0 ]
            ++ (oct 11 0) ++ [ 0 ];           # mtime
          suffix = [ 48 ] ++ zeros 355;
          checksum = sum prefix + 8 * 32 + sum suffix;
          header = prefix ++ oct 6 checksum ++ [ 0 32 ] ++ suffix;
          pad = mod (512 - mod (length bytes) 512) 512;
        in assert builtins.match "[a-zA-Z0-9][a-zA-Z0-9._-]{0,96}" name != null;
           assert length header == 512;
           header ++ bytes ++ zeros (pad + 1024);

      # 3 bytes -> 4 Base64 digits. Zero-fill the final group, then pad
      # the missing digits with '='. 19 groups make a 76-column line.
      base64 = bytes:
        let
          digits = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
          digit = i: substring i 1 digits;
          count = length bytes;
          byte = i:
            if i >= count then 0 else
            let b = elemAt bytes i;
            in assert isInt b && b >= 0 && b <= 255; b;
          group = j:
            let
              i = 3 * j;
              a = byte i;
              b = byte (i + 1);
              c = byte (i + 2);
            in digit (div a 4)
              + digit ((bitAnd a 3) * 16 + div b 16)
              + (if i + 1 < count then digit ((bitAnd b 15) * 4 + div c 64) else "=")
              + (if i + 2 < count then digit (bitAnd c 63) else "=");
        in concatStringsSep "" (genList group (div (count + 2) 3));

      # libarchive recognizes the begin-base64 envelope and decodes it
      # before reading the tar header. Only printable text enters toFile.
      envelope = bytes:
        let
          body = base64 bytes;
          rows = div (stringLength body + 75) 76;
          line = i: substring (76 * i) 76 body;
        in "begin-base64 644 image.tar\n"
          + concatStringsSep "\n" (genList line rows)
          + "\n====\n";

      materialize = name: bytes: builtins.derivation {
        inherit name;
        system = "builtin";
        builder = "builtin:unpack-channel";
        src = builtins.toFile "${name}.tar.b64" (envelope (archive name bytes));
        channelName = "bin";
      };
    in {
      lib = { inherit Elf64_Ehdr Elf64_Phdr pack le ascii elf64 x86 say
                      hello answer archive base64 envelope materialize; };
      packages.x86_64-linux = {
        default = materialize "nothing-but-nix" hello.image;
        answer = materialize "answer" answer.image;
      };

      # Check the encoding and build both artifacts using only the same
      # two builtin derivations. Run the programs with the commands above.
      checks.x86_64-linux = {
        hello =
          assert base64 [] == "";
          assert base64 [ 0 ] == "AA==";
          assert base64 [ 0 255 ] == "AP8=";
          assert base64 [ 251 255 255 ] == "+///";
          assert length hello.ehdr == 64 && length hello.phdr == 56;
          assert hello.segment.p_filesz == length hello.image;
          assert hello.header.e_entry == hello.segment.p_vaddr + 120;
          assert hello.address == hello.entry + length hello.code;
          self.packages.x86_64-linux.default;
        answer =
          assert answer.code == [ 191 6 0 0 0 107 255 7 184 60 0 0 0 15 5 ];
          self.packages.x86_64-linux.answer;
      };
    };
}
