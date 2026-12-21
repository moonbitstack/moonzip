// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
fn raw(s : String) -> Bytes {
  @base16.decode_lossy(s)
}

///|
/// The seven inputs every vector below is taken over: nothing, one byte, a long
/// run, text with a periodic tail, incompressible noise, a short cycle, and
/// seventy kilobytes — past the 32 KiB window, which is where a back-reference
/// that reaches too far would show.
fn sample(kind : Int32) -> Bytes {
  let out : Array[Byte] = []
  match kind {
    0 => ()
    1 => out.push(b'a')
    2 =>
      for _ in 0..<1000 {
        out.push(b'a')
      }
    3 =>
      for i in 0..<500 {
        for b in "the quick brown fox jumps over the lazy dog. " {
          out.push((b.to_int() % 256).to_byte())
        }
        out.push((i % 251).to_byte())
      }
    4 =>
      for i in 0..<3000 {
        out.push((i * 71 % 251).to_byte())
      }
    5 =>
      for i in 0..<2000 {
        out.push((i % 4).to_byte())
      }
    _ =>
      for i in 0..<70000 {
        out.push((i % 13).to_byte())
      }
  }
  Bytes::from_array(out)
}

///|
/// What our compressor writes at its default level. Every one of these was
/// handed to zlib, which got the input back — so this table says the output is
/// readable by others, not merely by us.
test "zlib reads what we write" {
  let cases = [
    (0, "0300"),
    (1, "4b0400"),
    (2, "4b1c05a360140c7b0000"),
    (5, "636064621ec5a378148fe2513c8a47f1d0c600"),
  ]
  for case in cases {
    let (kind, want) = case
    let source = sample(kind)
    assert_eq(@base16.encode(@deflate.deflate(source[:])), want)
    assert_eq(@deflate.inflate(raw(want)[:]), source)
  }
}

///|
/// The same, in the two containers.
test "the containers, as others read them" {
  let gzipped = [
    (0, "1f8b08000000000000ff03000000000000000000"),
    (1, "1f8b08000000000000ff4b040043beb7e801000000"),
    (2, "1f8b08000000000000ff4b1c05a360140c7b000003da389ae8030000"),
  ]
  for case in gzipped {
    let (kind, want) = case
    let source = sample(kind)
    assert_eq(@base16.encode(@gzip.gzip(source[:])), want)
    assert_eq(@gzip.gunzip(raw(want)[:]), source)
  }
  let zlibbed = [
    (0, "789c030000000001"),
    (1, "789c4b040000620062"),
    (2, "789c4b1c05a360140c7b0000f9d87af8"),
    (5, "789c636064621ec5a378148fe2513c8a47f1d0c600cd4b0bb9"),
  ]
  for case in zlibbed {
    let (kind, want) = case
    let source = sample(kind)
    assert_eq(@base16.encode(@zlib.zlib(source[:])), want)
    assert_eq(@zlib.unzlib(raw(want)[:]), source)
  }
}

///|
/// What others write, which is where dynamic Huffman comes in: our encoder
/// never emits one, and almost every stream in the world is one.
test "we read what zlib writes" {
  let cases = [
    (0, "0300"),
    (0, "0300"),
    (0, "0300"),
    (0, "010000ffff"),
    (1, "4b0400"),
    (1, "4b0400"),
    (1, "4b0400"),
    (1, "010100feff61"),
    (2, "4b4c1c05a321301a02c33d0400"),
    (2, "4b4c1c05a360140c770000"),
    (2, "4b4c1c05a360140c770000"),
    (
      2, "01e80317fc61616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161616161",
    ),
    (
      3, "95d4e3bb17060005e06c1bab7ed96eb5966ddbbcb96edd6eb66ddbb66ddb5a6d79d9dc3e0d7f41efc7f39cf7391f4f68bba040b71eed5b750cb40c09eed525d026b877a0438fce5dbb07827b06850442ffad3bb5e8db27d03ab86d8e4098ffe20febb0a4c3910e4f3a02e988a423918e4c3a0ae9a8a4a3918e4e3a06e998a463918e4d3a0ee9b8a4e3918e4f3a01e984a413914e4c3a09e9a4a493914e4efa27d22948a7249d8af4ff77fec3ff9d9ab6d3904e4b3a1de9f4a43390ce483a13e9cca4b390ce4a3a1be9eca47390ce493a17e9dca4f390ce4b3a1fe99f49e7275d80f42fa40b92fe957421d2854917215d947431d2c54997205d927429d2a54997215d967439d2e54957205d917425d2954957215d957435d2d549d7205d93742dd2b549d7215d97743dd2f5493720dd907423d28d493721dd947433d2cd49b720dd92742bd2ad4907916e43ba2de976a4db93ee40ba23e94ea43b93ee423a987457d2dd488790ee4e3a94740fd23d49f722dd9b741fd27d49f723dd9ff400d203490f223d98f410d243490f233d9cf408d223498f223d9af418d263498f233d9ef404d213494f223d99f414d253494f233d9df40cd23349cf223d9bf41cd27349cf233d9ff402d20b492f22bd98f412d24b492f23bd9cf40ad22b49af22bd9af41ad26b49af23bd9ef406d21b496f22bd99f416d25b496f23bd9df40ed23b49ef22bd9bf41ed27b49ef23bd9ff401d207491f227d98f411d247491f237d9cf409d227499f227d9af419d267499f237d9ef405d217495f227d99f415d257495f237d9df40dd23749df227d9bf41dd2bf91be4bfa1ee9df49ff41fa3ee907a41f927e44fa31e927a49f92fe93f433d2cf49bf20fd92f42bd2af49bf21fd96f43bd2ef497f20fd91f427d29f497f21fd95f437d2df49ff45fa6fd2614887251d8e7478d2114847241d897464d2514847251d8d7474d23148c7241d8b746cd27148c7251d8f747cd2094827249d887462d2494827259d8c7472d23f914e413a25e954a403a453934e433a2de974a4d393ce403a23e94ca43393ce423a2be96ca4b393ce413a27e95ca47393ce433a2fe97ca47f269d9f7401d2bf902e48fa57d2854817265d847451d2c54817275d827449d2a54897265d867459d2e54897275d817445d2954857265d857455d2d54857275d83744dd2b548d7265d87745dd2f548d727dd807443d28d483726dd847453d2cd483727dd82744bd2ad48b7261d44ba0de9b6a4db916e4fba03e98ea43b91ee4cba0be960d25d4977231d42ba3be950d23d48f724dd8b746fd27d48f725dd8f747fd203480f243d88f460d243480f253d8cf470d223488f243d8af468d263488f253d8ef478d213484f243d89f464d253484f253d8df474d23348cf243d8bf46cd27348cf253d8ff47cd20b482f24bd88f462d24b482f25bd8cf472d22b48af24bd8af46ad26b48af25bd8ef47ad21b486f24bd89f466d25b486f25bd8df476d23b48ef24bd8bf46ed27b48ef25bd8ff47ed207481f247d88f461d247481f257d8cf471d227489f247d8af469d267489f257d8ef479d217485f247d89f465d257485f257d8df475d23748df247d8bf46dd27748ff46fa2ee97ba47f27fd07e9fba41f907e48fa11e9c7a49f907e4afa4fd2cf483f27fd82f44bd2af48bf26fd86f45bd2ef48bf27fd81f447d29f487f26fd85f457d2df487fff07",
    ),
    (
      3, "eddad7a3d7031c80e18c24a21019d197cc906c6594483659d9699c76fdea744ecb68d99a52f6ce685094bda22814ca2a4d1495551ac615f79fabe7fe73fd3e7fc25bd1b9ace85dd9a57db7a25d79a95fcfa263a97fd1b5b247af3e45a96f597951f17feede76e080a243a953c3a24a85e8ad486f4d7a1bd2db92ae4a7a3bd2d5486f4fba3ae91d48ef48ba06e99d48ef4cba26e95aa47721bd2be9dd48d726bd3be93d48d721bd27e9bd48ef4d7a1fd27549ef4b7a3fd2f54817a4f7277d00e9faa40f247d10e983491f42fa50d287916e40fa70d247903e927443d247916e44fa68d2c7903e96f471a48f277d02e913499f44ba31e926a44f267d0ae953499f46ba29e966a44f27dd9cf419a4cf24dd82f459a45b923e9bf439a4cf257d1ee9f3495f40fa42d21791be98742bd29790be94f465a42f277d05e9d6a4af247d15e9ab495f43fa5ad2d791be9e741bd237906e4bba1de9f6a43b902e23dd917427d29d497721dd957437d2dd49f720dd937489742fd2bd499793ee43ba827425e9bea4fb91ee4f7a00e981a46f247d13e99b49df427a10e9c1a487901e4a7a18e95b49df46fa76d27790be93f45da4ef267d0fe9e1a447901e497a14e9d1a4c790be97f458d2f7911e477a3ce9fb493f40fa41d20f917e98f423a41f25fd18e9c7493f41fa49d24f917e9af404d2cf907e96f473a49f273d91f424d293494f21fd02e917494f253d8df44ba45f263d9df40cd2af907e95f46ba45f27fd06e93749bf45fa6dd2ef907e97f47ba467927e9ff407a467919e4dfa43d21f919e437a2ee98f497f42fa53d2f348cf27fd19e9cf497f417a01e985a4bf24fd15e9af497f43fa5bd28b482f26fd1de925a497925e467a39e915a45792fe9ef40fa47f24bd8af46ad23f91fe99f41ad26b49af23fd0be95f49ff46fa77d27f905e4f7a03e93f496f24bd89f466d25b48ff45fa6fd2ff90fe977415d27946479d6774d47946479d6774d47946479d6774d47946479d6774d47946479d6774d47946479d6774d47946479d6774d47946479d6774d47946479d6774d47946479d6774d47946479d6774d47946479d6774d47946479d6774d47946479d6774d47946479d6774d47946479d6774d47946479d6774d47946479d6774d47946479d6774d47946479d6774d47946478d67f47f",
    ),
    (
      3, "edda67a3ce051c80e184488a3434c4bf92d110da14d2204ab64a2a6771e673cef11c676821a31d2d54c84a19291acac828ca685144192dda69ea557d85eb4daf7eafefeb23dce9a1d94949596e667e92519a2a2f4a725215495e5961f1b024353cbb3449ff970b0657552659a921ad9243d2a2ab913e947475d23548d7247d18e95aa46b933e9c741dd24790ae4bfa48d24791ae47ba3ee9a34937207d0ce963491f47fa78d20d499f40fa44d227913e997423d2a7906e4cba09e984f4a9a44f237d3ae9a6a4cf20dd8c7473d22d48b7247d26e9b3489f4dfa1cd2ad489f4bba35e936a4db923e8ff4f9a42f207d21e98b485f4cfa12d2ed48b7277d29e9cb487720dd917427d29793ee4cfa0ad25792be8af4d5a4bb90ee4afa1ad2dd4877277d2de9eb48f7207d3de99ea47b91ee4dba0fe9bea4fb91ee4f7a00e91b48df48fa26d20349df4c7a10e95b48df4afa36d283496790ce249d453a9b740ee921a48792ce259d473a9f7401e942d245a453a48b4997902e253d8c749a7419e9e1a4cb495790ae245d457a04e9db49df41fa4ed27791be9bf448d2a3488f267d0fe931a4c7921e477a3ce97b49df47fa7ed20f907e90f443a41f26fd08e909a427927e94f463a41f27fd04e927494f223d99f414d24f917e9af433a4a7929e467a3ae96749cf203d93f42cd2b349cf21fd1ce9b9a49f27fd02e979a4e7935e407a21e917492f22fd12e997492f26bd84f42ba45f25fd1ae9d7492f25fd06e937492f23bd9cf40ad22b49bf457a15e9d5a4d7905e4bfa6dd2ef905e477a3de97749bf477a03e98da43791de4cfa7dd21f90fe90f447a43f26bd85f456d29f90fe94f436d2db497f467a07e99da43f27fd05e95da47793de437a2fe92f497f45fa6bd2df90fe96f43ed2fb497f47fa7bd23f90fe91f44fa47f26fd0be95f491f20fd1be9df49ff41fa4fd27f91fe9bf441d2ffa4e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3ff9733fa5f",
    ),
    (
      4, "6370efbbaa98b1fe9b53e70599e4551f6d5b4e8bc72d7d63517f4c2872c173e3aa83bc21b31fe995eee1f09f7657b3603bb3d7c41b2ad99b7ebaf65c964f5bfbc5a1fd9c54e28af7d64d27456316bf32ab3d22103eefa961c57eeea0990f748a77b1f94eb9ad9eb795d1a3ff9a52e686efce5d176553567fb26b3d2311bfecad65c371e1a8852f4caa0ff185ce79ac5fb6973360fa3dadc21d2cde936eaae66cfee5d67b45217ddd57c78ef3d2492b3fd8349f128b5df2dabceea860c4fc674695077882673dd42dd9cdee37f58e46fe3626cf09d795b336fe70e9be2497bae6b37ddb59c984e5efac1a4f88442f7a695a73983f6cee1383f27d5c8133ee6b17ed64f5997c4b2d770bc3a8d747637d34c18fe6f5d1626eb4841faddc46ebf5d126cd686b6ea8346401",
    ),
    (
      4, "6370efbbaa98b1fe9b53e70599e4551f6d5b4e8bc72d7d63517f4c2872c173e3aa83bc21b31fe995eee1f09f7657b3603bb3d7c41b2ad99b7ebaf65c964f5bfbc5a1fd9c54e28af7d64d27456316bf32ab3d22103eefa961c57eeea0990f748a77b1f94eb9ad9eb795d1a3ff9a52e686efce5d176553567fb26b3d2311bfecad65c371e1a8852f4caa0ff185ce79ac5fb6973360fa3dadc21d2cde936eaae66cfee5d67b45217ddd57c78ef3d2492b3fd8349f128b5df2dabceea860c4fc674695077882673dd42dd9cdee37f58e46fe3626cf09d795b336fe70e9be2497bae6b37ddb59c984e5efac1a4f88442f7a695a73983f6cee1383f27d5c8133ee6b17ed64f5997c4b2d770bc3a8d747bd3eeaf551af8f7a7dd4eba35e1ff5faa8d747bd3e54bc0e00",
    ),
    (
      4, "6370efbbaa98b1fe9b53e70599e4551f6d5b4e8bc72d7d63517f4c2872c173e3aa83bc21b31fe995eee1f09f7657b3603bb3d7c41b2ad99b7ebaf65c964f5bfbc5a1fd9c54e28af7d64d27456316bf32ab3d22103eefa961c57eeea0990f748a77b1f94eb9ad9eb795d1a3ff9a52e686efce5d176553567fb26b3d2311bfecad65c371e1a8852f4caa0ff185ce79ac5fb6973360fa3dadc21d2cde936eaae66cfee5d67b45217ddd57c78ef3d2492b3fd8349f128b5df2dabceea860c4fc674695077882673dd42dd9cdee37f58e46fe3626cf09d795b336fe70e9be2497bae6b37ddb59c984e5efac1a4f88442f7a695a73983f6cee1383f27d5c8133ee6b17ed64f5997c4b2d770bc3a8d747bd3eeaf551af8f7a7dd4eba35e1ff5faa8d747bd3e54bc0e00",
    ),
    (5, "636064626618c5a361309a0646d3c0681a184d03a3696048a70100"),
    (5, "636064626618c5a378148fe2513c8a47f190c600"),
    (5, "636064626618c5a378148fe2513c8a47f190c600"),
    (
      6, "edd7b71100300804309ce3fef37a09972a6939c22b522eb5f531d73e37147a600eec827be026fa0bdea14820168986e23122901119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119911119fd90d103",
    ),
    (
      6, "edc7370100300c00a0744fff7a6ba2277c44caa5b63ee6dae786888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888fcc803",
    ),
    (
      6, "edc7370100300c00a0744fff7a6ba2277c44caa5b63ee6dae786888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888fcc803",
    ),
  ]
  for case in cases {
    let (kind, stream) = case
    assert_eq(@deflate.inflate(raw(stream)[:]), sample(kind))
  }
}

///|
/// Containers written by others.
test "we read containers others wrote" {
  let cases = [
    (0, "1f8b08000000000002ff03000000000000000000"),
    (0, "78da030000000001"),
    (1, "1f8b08000000000002ff4b040043beb7e801000000"),
    (1, "78da4b040000620062"),
    (2, "1f8b08000000000002ff4b4c1c05a360140c77000003da389ae8030000"),
    (2, "78da4b4c1c05a360140c770000f9d87af8"),
    (
      3, "1f8b08000000000002ffedda67a3ce051c80e184488a3434c4bf92d110da14d2204ab64a2a6771e673cef11c676821a31d2d54c84a19291acac828ca685144192dda69ea557d85eb4daf7eafefeb23dce9a1d94949596e667e92519a2a2f4a725215495e5961f1b024353cbb3449ff970b0657552659a921ad9243d2a2ab913e947475d23548d7247d18e95aa46b933e9c741dd24790ae4bfa48d24791ae47ba3ee9a34937207d0ce963491f47fa78d20d499f40fa44d227913e997423d2a7906e4cba09e984f4a9a44f237d3ae9a6a4cf20dd8c7473d22d48b7247d26e9b3489f4dfa1cd2ad489f4bba35e936a4db923e8ff4f9a42f207d21e98b485f4cfa12d2ed48b7277d29e9cb487720dd917427d29793ee4cfa0ad25792be8af4d5a4bb90ee4afa1ad2dd4877277d2de9eb48f7207d3de99ea47b91ee4dba0fe9bea4fb91ee4f7a00e91b48df48fa26d20349df4c7a10e95b48df4afa36d283496790ce249d453a9b740ee921a48792ce259d473a9f7401e942d245a453a48b4997902e253d8c749a7419e9e1a4cb495790ae245d457a04e9db49df41fa4ed27791be9bf448d2a3488f267d0fe931a4c7921e477a3ce97b49df47fa7ed20f907e90f443a41f26fd08e909a427927e94f463a41f27fd04e927494f223d99f414d24f917e9af433a4a7929e467a3ae96749cf203d93f42cd2b349cf21fd1ce9b9a49f27fd02e979a4e7935e407a21e917492f22fd12e997492f26bd84f42ba45f25fd1ae9d7492f25fd06e937492f23bd9cf40ad22b49bf457a15e9d5a4d7905e4bfa6dd2ef905e477a3de97749bf477a03e98da43791de4cfa7dd21f90fe90f447a43f26bd85f456d29f90fe94f436d2db497f467a07e99da43f27fd05e95da47793de437a2fe92f497f45fa6bd2df90fe96f43ed2fb497f47fa7bd23f90fe91f44fa47f26fd0be95f491f20fd1be9df49ff41fa4fd27f91fe9bf441d2ffa4e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3ff9733fa5fc17d17f1d8590000",
    ),
    (
      3, "78daedda67a3ce051c80e184488a3434c4bf92d110da14d2204ab64a2a6771e673cef11c676821a31d2d54c84a19291acac828ca685144192dda69ea557d85eb4daf7eafefeb23dce9a1d94949596e667e92519a2a2f4a725215495e5961f1b024353cbb3449ff970b0657552659a921ad9243d2a2ab913e947475d23548d7247d18e95aa46b933e9c741dd24790ae4bfa48d24791ae47ba3ee9a34937207d0ce963491f47fa78d20d499f40fa44d227913e997423d2a7906e4cba09e984f4a9a44f237d3ae9a6a4cf20dd8c7473d22d48b7247d26e9b3489f4dfa1cd2ad489f4bba35e936a4db923e8ff4f9a42f207d21e98b485f4cfa12d2ed48b7277d29e9cb487720dd917427d29793ee4cfa0ad25792be8af4d5a4bb90ee4afa1ad2dd4877277d2de9eb48f7207d3de99ea47b91ee4dba0fe9bea4fb91ee4f7a00e91b48df48fa26d20349df4c7a10e95b48df4afa36d283496790ce249d453a9b740ee921a48792ce259d473a9f7401e942d245a453a48b4997902e253d8c749a7419e9e1a4cb495790ae245d457a04e9db49df41fa4ed27791be9bf448d2a3488f267d0fe931a4c7921e477a3ce97b49df47fa7ed20f907e90f443a41f26fd08e909a427927e94f463a41f27fd04e927494f223d99f414d24f917e9af433a4a7929e467a3ae96749cf203d93f42cd2b349cf21fd1ce9b9a49f27fd02e979a4e7935e407a21e917492f22fd12e997492f26bd84f42ba45f25fd1ae9d7492f25fd06e937492f23bd9cf40ad22b49bf457a15e9d5a4d7905e4bfa6dd2ef905e477a3de97749bf477a03e98da43791de4cfa7dd21f90fe90f447a43f26bd85f456d29f90fe94f436d2db497f467a07e99da43f27fd05e95da47793de437a2fe92f497f45fa6bd2df90fe96f43ed2fb497f47fa7bd23f90fe91f44fa47f26fd0be95f491f20fd1be9df49ff41fa4fd27f91fe9bf441d2ffa4e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3e38c8e333acee838a3ff9733fa5f9993bfb8",
    ),
    (
      4, "1f8b08000000000002ff6370efbbaa98b1fe9b53e70599e4551f6d5b4e8bc72d7d63517f4c2872c173e3aa83bc21b31fe995eee1f09f7657b3603bb3d7c41b2ad99b7ebaf65c964f5bfbc5a1fd9c54e28af7d64d27456316bf32ab3d22103eefa961c57eeea0990f748a77b1f94eb9ad9eb795d1a3ff9a52e686efce5d176553567fb26b3d2311bfecad65c371e1a8852f4caa0ff185ce79ac5fb6973360fa3dadc21d2cde936eaae66cfee5d67b45217ddd57c78ef3d2492b3fd8349f128b5df2dabceea860c4fc674695077882673dd42dd9cdee37f58e46fe3626cf09d795b336fe70e9be2497bae6b37ddb59c984e5efac1a4f88442f7a695a73983f6cee1383f27d5c8133ee6b17ed64f5997c4b2d770bc3a8d747bd3eeaf551af8f7a7dd4eba35e1ff5faa8d747bd3e54bc0e0020620434b80b0000",
    ),
    (
      4, "78da6370efbbaa98b1fe9b53e70599e4551f6d5b4e8bc72d7d63517f4c2872c173e3aa83bc21b31fe995eee1f09f7657b3603bb3d7c41b2ad99b7ebaf65c964f5bfbc5a1fd9c54e28af7d64d27456316bf32ab3d22103eefa961c57eeea0990f748a77b1f94eb9ad9eb795d1a3ff9a52e686efce5d176553567fb26b3d2311bfecad65c371e1a8852f4caa0ff185ce79ac5fb6973360fa3dadc21d2cde936eaae66cfee5d67b45217ddd57c78ef3d2492b3fd8349f128b5df2dabceea860c4fc674695077882673dd42dd9cdee37f58e46fe3626cf09d795b336fe70e9be2497bae6b37ddb59c984e5efac1a4f88442f7a695a73983f6cee1383f27d5c8133ee6b17ed64f5997c4b2d770bc3a8d747bd3eeaf551af8f7a7dd4eba35e1ff5faa8d747bd3e54bc0e004293b92e",
    ),
    (
      5, "1f8b08000000000002ff636064626618c5a378148fe2513c8a47f190c600556be5cdd0070000",
    ),
    (5, "78da636064626618c5a378148fe2513c8a47f190c600cd4b0bb9"),
    (
      6, "1f8b08000000000002ffedc7370100300c00a0744fff7a6ba2277c44caa5b63ee6dae786888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888fcc803bcad977770110100",
    ),
    (
      6, "78daedc7370100300c00a0744fff7a6ba2277c44caa5b63ee6dae786888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888888fcc803ddb468e7",
    ),
  ]
  let mut which = 0
  for case in cases {
    let (kind, stream) = case
    let source = sample(kind)
    if which % 2 == 0 {
      assert_eq(@gzip.gunzip(raw(stream)[:]), source)
    } else {
      assert_eq(@zlib.unzlib(raw(stream)[:]), source)
    }
    which += 1
  }
  // A gzip stream carrying a file name and a comment — the header fields our
  // own writer leaves out by default and every reader must skip.
  assert_eq(
    @gzip.gunzip(
      raw(
        "1f8b08180000000000ff612e747874006120636f6d6d656e74004b040043beb7e801000000",
      )[:],
    ),
    sample(1),
  )
}

///|
/// The two checksums, against the values zlib computes.
test "the checksums" {
  let crcs = [
    ("", 0x00000000U),
    ("68656c6c6f", 0x3610A686U),
    (
      "54686520717569636b2062726f776e20666f78206a756d7073206f76657220746865206c617a7920646f67",
      0x414FA339U,
    ),
    ("313233343536373839", 0xCBF43926U),
  ]
  for case in crcs {
    let (text, want) = case
    assert_eq(@gzip.crc32(raw(text)[:]), want)
  }
  let adlers = [
    ("", 0x00000001U),
    ("68656c6c6f", 0x062C0215U),
    (
      "54686520717569636b2062726f776e20666f78206a756d7073206f76657220746865206c617a7920646f67",
      0x5BDC0FDAU,
    ),
    ("313233343536373839", 0x091E01DEU),
  ]
  for case in adlers {
    let (text, want) = case
    assert_eq(@zlib.adler32(raw(text)[:]), want)
  }
}

///|
/// The level means what it means everywhere else: 0 stores, 9 searches hardest,
/// and the default is 6 because that is zlib's, Go's, Python's and Node's.
///
/// The one input where it shows is the periodic text; on a long run of one byte
/// or a short cycle the first match found is already the best one, so every
/// level above 0 agrees.
test "the level reaches the compressor" {
  let text = sample(3)
  let stored = @deflate.deflate(text[:], level=0)
  let fastest = @deflate.deflate(text[:], level=1)
  let default_ = @deflate.deflate(text[:])
  let hardest = @deflate.deflate(text[:], level=9)
  // Level 0 stores: bigger than the input by the block headers alone.
  assert_true(stored.length() > text.length())
  assert_true(fastest.length() > default_.length())
  assert_true(default_.length() > hardest.length())
  // And every one of them reads back.
  for made in [stored, fastest, default_, hardest] {
    assert_eq(@deflate.inflate(made[:]), text)
  }
  // Level 0 on the empty input is still a well-formed stream.
  assert_eq(@deflate.inflate(@deflate.deflate(b""[:], level=0)[:]), b"")
}

///|
/// Nothing was lost when the default moved from a search depth of 256 to zlib's
/// level 6: the old bytes are what `level=7` writes, because 256 is the depth
/// level 7 uses.
test "the previous default is still reachable" {
  let want = "eddad3b6150a1886e1b66d7b6ebb6ddbf6cec6ca356bd5cab66ddbb66ddbb6eda3465d41cf6163fc87dff89e4b78cb144a49944a2b9caf68226f6ab25c89448164f94491b4e2254b27926553521397ef62792a5648e44f164c9f4847fa3ad2d793be81f48da46f227d33e95b48df4afa36d2b793be83f49da4ef227d37e97b48df4bfa3ed2f7937e80f483a41f22fd30e947483f4afa31d28f937e82f493a49f22fd34e967485f9957ad9f25fd1ce9e749bf40fa45d22f917e99f42ba45f25fd1ae9d749bf41fa4dd2e949bf45fa6dd2ef907e97f47ba4df27fd01e90f497f44fa63d29f90fe94f467a43f27fd05e92f497f45fa6bd2df90fe96f477a4bf27fd03e91f49ff44fa67d2bf90fe95f46fa47f27fd07e93f49ff45fa6fd2ff90fe97f47fa4ff279d817446d2994867269d857456d2d94867279d83744ed2b948e7269d87745ed2f948e7279d42ba00e982a40b912e4cba08e9a2a48b912e4eba04e924e992a44b914e255d9a7419d269a4cb922e47ba3ce90aa42b92ae44ba32e92aa4ab92ae46ba3ae91aa46b92ae45ba36e93aa4eb92ae47ba3ee906a41b926e44ba31e926a49b926e46ba39e916a45b926e45ba35e936a4db926e47ba3de90ea43b92ee44ba33e92ea4bb92ee46ba3be91ea47b92ee45ba37e93ea4fb92ee47ba3fe901a407921e447a30e921a487921e467a38e911a447921e457a34e931a4c7921e477a3ce909a427929e447a32e929a4a7929e467a3ae919a467929e457a36e939a4e7929e477a3ee905a417925e447a31e925a497925e467a39e915a457925e457a35e935a4d7925e477a3de90da43792de447a33e92da4b792de467a3be91da47792de457a37e93da4f792de477a3fe903a40f923e44fa30e923a48f923e46fa38e913a44f923e45fa34e933a4cf923e47fa3ce90ba42f924e473acae828a3a38c8e323aca68d1514647191d657494d151468b8e323acae828a3a38c8e325a7494d1514647191d657494d1a2a38c8e323acae828a3a38c161d657494d1514647191d65b4e828a3a38c8e323acae828a34547191d657494d1514647192d3acae828a3afb132fa12"
  assert_eq(@base16.encode(@deflate.deflate(sample(3)[:], level=7)), want)
  assert_eq(@base16.encode(@deflate.deflate(sample(3)[:], chain=256)), want)
  // And `chain` overrides the level, for someone who would rather not go
  // through one.
  assert_eq(
    @deflate.deflate(sample(3)[:], level=1, chain=256).length(),
    raw(want).length(),
  )
}

///|
/// A compressed stream says nothing about how far it expands, so a reader
/// handling input from elsewhere can say how much it is prepared to hold.
test "inflate can be bounded" {
  let bomb = @deflate.deflate(sample(6)[:])
  assert_true(bomb.length() < 1000)
  assert_eq(@deflate.inflate(bomb[:]).length(), 70000)
  try @deflate.inflate(bomb[:], limit=1000) |> ignore catch {
    e => assert_eq(e, Exceeded(limit=1000))
  } noraise {
    _ => fail("seventy kilobytes passed a limit of one thousand")
  }
  // The bound reaches the containers too.
  try @gzip.gunzip(@gzip.gzip(sample(6)[:])[:], limit=1000) |> ignore catch {
    e => assert_eq(e, Exceeded(limit=1000))
  } noraise {
    _ => fail("the bound did not reach gunzip")
  }
  try @zlib.unzlib(@zlib.zlib(sample(6)[:])[:], limit=1000) |> ignore catch {
    e => assert_eq(e, Exceeded(limit=1000))
  } noraise {
    _ => fail("the bound did not reach unzlib")
  }
  // A limit the output fits under changes nothing.
  assert_eq(@deflate.inflate(bomb[:], limit=70000).length(), 70000)
}

///|
/// The gzip header fields: zero and absent by default so the output is
/// reproducible, and settable for a stream that is a file.
test "the gzip header is a knob" {
  let body = sample(2)
  // The default: no name, no comment, no modification time.
  let plain = @gzip.gzip(body[:])
  assert_eq(plain[3].to_int(), 0x00)
  for i in 4..<8 {
    assert_eq(plain[i].to_int(), 0)
  }
  assert_eq(@gzip.gzip(body[:]), @gzip.gzip(body[:]))
  // With them, and a reader gets the same bytes back.
  let dressed = @gzip.gzip(
    body[:],
    mtime=0x5F5E1000U,
    name="a.txt",
    comment="a note",
    os=3,
  )
  assert_eq(dressed[3].to_int(), 0x18)
  assert_eq(dressed[9].to_int(), 3)
  assert_eq(@gzip.gunzip(dressed[:]), body)
  // The level reaches the informational byte as well as the compressor.
  assert_eq(@gzip.gzip(body[:], level=9)[8].to_int(), 2)
  assert_eq(@gzip.gzip(body[:], level=1)[8].to_int(), 4)
  assert_eq(@gzip.gzip(body[:], level=6)[8].to_int(), 0)
}

///|
/// The zlib header says which window was used and roughly how hard the encoder
/// worked, and the check bits have to add up either way.
test "the zlib header is a knob" {
  let body = sample(3)
  for window in [1024, 8192, 32768] {
    let made = @zlib.zlib(body[:], window~)
    let cmf = made[0].to_int()
    let flg = made[1].to_int()
    assert_eq(cmf & 0x0F, 8)
    assert_eq((cmf * 256 + flg) % 31, 0)
    assert_eq(@zlib.unzlib(made[:]), body)
  }
  for level in [1, 3, 6, 9] {
    let made = @zlib.zlib(body[:], level~)
    assert_eq((made[0].to_int() * 256 + made[1].to_int()) % 31, 0)
    assert_eq(@zlib.unzlib(made[:]), body)
  }
}

///|
/// Each check on the way back is a parameter, for a stream that is known to be
/// damaged and whose readable part is still wanted.
test "the checks on the way back are knobs" {
  let body = @gzip.gzip(b"hello"[:])
  let bent = body.to_array()
  bent[bent.length() - 5] = (bent[bent.length() - 5].to_int() ^ 0xFF).to_byte()
  let broken = Bytes::from_array(bent)
  // The default refuses it.
  try @gzip.gunzip(broken[:]) |> ignore catch {
    _ => ()
  } noraise {
    _ => fail("a wrong checksum was accepted by default")
  }
  // And with the check off, what was in it comes out.
  assert_eq(@gzip.gunzip(broken[:], checksum=false), b"hello")
  let z = @zlib.zlib(b"hello"[:]).to_array()
  z[z.length() - 1] = (z[z.length() - 1].to_int() ^ 0xFF).to_byte()
  assert_eq(@zlib.unzlib(Bytes::from_array(z)[:], checksum=false), b"hello")
}

///|
/// What a reader must refuse rather than return something plausible for.
test "a broken stream is refused" {
  let body = @gzip.gzip(b"hello"[:])
  let bent = body.to_array()
  bent[12] = (bent[12].to_int() ^ 0xFF).to_byte()
  try @gzip.gunzip(Bytes::from_array(bent)[:]) |> ignore catch {
    _ => ()
  } noraise {
    _ => fail("a corrupted gzip stream was accepted")
  }
  try @gzip.gunzip(body[0:body.length() - 3]) |> ignore catch {
    _ => ()
  } noraise {
    _ => fail("a truncated gzip stream was accepted")
  }
  try @gzip.gunzip(b"not a gzip stream at all, no"[:]) |> ignore catch {
    e => assert_true(e is @moonzip.Header(_))
  } noraise {
    _ => fail("arbitrary bytes were read as gzip")
  }
  let z = @zlib.zlib(b"hello"[:]).to_array()
  z[1] = (z[1].to_int() ^ 1).to_byte()
  try @zlib.unzlib(Bytes::from_array(z)[:]) |> ignore catch {
    e => assert_true(e is @moonzip.Header(_))
  } noraise {
    _ => fail("a bad zlib header was accepted")
  }
  try @deflate.inflate(raw("0302")[:]) |> ignore catch {
    _ => ()
  } noraise {
    _ => fail("a distance past the start was accepted")
  }
  try @deflate.inflate(raw("07")[:]) |> ignore catch {
    e => assert_true(e is @moonzip.Header(_) || e is @moonzip.Truncated(_))
  } noraise {
    _ => fail("block type 3 was accepted")
  }
}

///|
test "panic a level outside zero to nine is a mistake in the program" {
  @deflate.deflate(b"hello"[:], level=10) |> ignore
}

///|
/// A compressible body must actually come out smaller, or the compressor is
/// only a container.
test "compression compresses" {
  let text = sample(3)
  assert_true(@deflate.deflate(text[:]).length() * 4 < text.length())
  let run = sample(2)
  assert_true(@deflate.deflate(run[:]).length() < 20)
  let noise = sample(4)
  assert_true(@deflate.deflate(noise[:]).length() < noise.length() * 2)
}

///|
/// A compressed block followed by a stored one, which is the transition that a
/// Huffman look-ahead can break.
///
/// A look-ahead pulls bytes into the accumulator before it knows how many it will
/// use. A stored block then aligns, and an `align` that merely empties the
/// accumulator throws those bytes away — the stored block's payload loses its
/// first byte and everything after it decodes to rubbish. Text that compresses
/// followed by bytes that do not is the shape that puts the two block kinds next
/// to each other, so it is the shape worth keeping a test for.
test "a stored block after a compressed one reads back" {
  let out : Array[Byte] = []
  for b in sample(3) {
    out.push(b)
  }
  let mut state : UInt32 = 12345U
  for _ in 0..<4000 {
    state = state * 1103515245U + 12345U
    out.push(((state >> 16) & 0xFF).to_byte())
  }
  let body = Bytes::from_array(out)
  let packed = @deflate.deflate(body[:])
  assert_eq(@deflate.inflate(packed[:]), body)
}

///|
/// The container takes the strategy the compressor does: the same parameter on
/// `gzip` reaches the DEFLATE writer inside it, so a caller compressing a body
/// through the container gets the same choice of parse as one that compresses
/// the raw stream.
test "the gzip container takes the long-match strategy" {
  let body = sample(3)
  for strat in [@deflate.Strategy::Greedy, @deflate.Strategy::LongMatch] {
    let packed = @gzip.gzip(body[:], strategy=strat)
    assert_eq(@gzip.gunzip(packed[:]), body)
  }
  // And a body that repeats at more than one period: the long-match parse
  // writes fewer bytes than the greedy one, with the CRC and length still
  // checked on the way back.
  let words = ["the", "and", "brown", "fox", "jumps", "over", "lazy", "dog"]
  let text : Array[Byte] = []
  let mut s : UInt32 = 123456U
  while text.length() < 120000 {
    s = s * 1103515245U + 12345U
    let w = words[(s >> 16).reinterpret_as_int() % 8]
    for b in w {
      text.push((b.to_int() & 0xFF).to_byte())
    }
    text.push(b' ')
  }
  let long_body = Bytes::from_array(text)
  let greedy = @gzip.gzip(long_body[:])
  let long = @gzip.gzip(long_body[:], strategy=LongMatch)
  assert_true(long.length() < greedy.length())
  assert_eq(@gzip.gunzip(long[:]), long_body)
}
