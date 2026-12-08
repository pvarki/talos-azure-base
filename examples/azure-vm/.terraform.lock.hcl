# Holds the providers for both terraform (registry.terraform.io) and tofu
# (registry.opentofu.org). Each tool's init keeps only its own entries, so
# `make test-tf` restores this file afterwards.

provider "registry.terraform.io/hashicorp/azurerm" {
  version     = "5.16.0"
  constraints = "~> 5.16"
  hashes = [
    "h1:zQhYJfjPBmXz9sRgxtgEy85UQaw00GEs7ozs5Jg90vY=",
    "zh:00ce79448baa899f9468bbf1dbf213457f58343337a81e94d5050740ba479aa1",
    "zh:013bcf46cc8963c82624a9608bcf0184ef8f8dd696d646de6462e5614bd78bc5",
    "zh:2229ff9b141d69500bae5a90c04ba16b3a6571601c27656916f0b0781db28e2a",
    "zh:67a8fc54ae71dddb719a54a7e6be9f5207d56b04aca6c443f7da2872d63015c7",
    "zh:6a8d92eb894d3d35ee6023a6176db50512669146ba37abfe2e3d383855471a94",
    "zh:6f95ecf8a391eeafb0f45f5340e9c889bae7351938a9fc33154b05f71528e787",
    "zh:78d5eefdd9e494defcb3c68d282b8f96630502cac21d1ea161f53cfe9bb483b3",
    "zh:8071e22e793aa7555692fd446f04f124ac681da8c9300955e415305561e9687a",
    "zh:947a501623e4fb2eb690d038cd2eae6196ac43d7a580c383b901f8d42256966d",
    "zh:b7ecd73aa1ac210712cfe183ab4eded9ae5f0de6fca4478c599da981e4ad4f18",
    "zh:be29745b6f7a36aebf4c9012d591e4431e5dffe67a194d6193f0f505a5407839",
    "zh:ee6d38cb6b50ff3631cd5418ab054855821790e7f9bfbd7afb6331236a99893b",
  ]
}

provider "registry.terraform.io/hashicorp/tls" {
  version     = "4.4.2"
  constraints = "~> 4.4"
  hashes = [
    "h1:cMw+jmw1zbZ2Tgl2zwm1pU3S5jySk9i2W3ZRzu7YaVI=",
    "zh:034fdb3f45f0fe3e6fc905bfe451eab8f7055c253f27c787470f550621993c4b",
    "zh:16a5d4055a8e2f6d35e139d6c4c23fb8c53d9f6105b8d509030bb9720b301e02",
    "zh:2d4009339fcbb2c9c2fe0eeb1cd9154d8bc06794c1c34265a32f97a5a56001f7",
    "zh:3ee85048c51bbc06c7327c5aadf621e360d87fa39fbf7910eabb2a4e9edd98d4",
    "zh:4d5ba1e4e9c5054ff123286a53d8d3e082818f20162f5cbdd3b0c634fab0b3f6",
    "zh:4e55f5c32d9e2e87eec31a874535a4916ba5add06c1123dd4ae5d5c0909f785d",
    "zh:8cd5cd017c2e8c93f9beb7f54776480210f22b2498a8fdf90dc01dfdf0930ba2",
    "zh:a3996a6ffa641d1670cebde54421441f858104702a3c512c85b832eab3eaf564",
    "zh:ab88ea84cef01a0cbdc8f65fb67fc6e840ad1475844a0f4995a7559816bc592e",
    "zh:aef59a5322085ec071013fa79621ec75716846ce25f98fb181233df657e60d03",
    "zh:dfb0f5cfe5b139cdddb941baae0d40f793c7080546f7a46988c5df2644c010bb",
    "zh:e5b9b260e468fed152a31a7a815eaf4cb048e579857d7da883cdf6fa012415f9",
    "zh:f569b65999264a9416862bca5cd2a6177d94ccb0424f3a4ef424428912b9cb3c",
  ]
}

provider "registry.terraform.io/siderolabs/talos" {
  version     = "0.12.0"
  constraints = "~> 0.12.0"
  hashes = [
    "h1:MROf5tBE/arrhUXKFBDxVIV2GEp++m+ZfmeEcCBVmUA=",
    "zh:0fa82a384b25a58b65523e0ea4768fa1212b1f5cfc0c9379d31162454fedcc9d",
    "zh:361543a6a5fae426bffb2930cbfd76de3d2763ca262cfc7d940a2dd6a6080043",
    "zh:84ec4c9552435598c03f9e70172ac6b728cd1d2b2fb82fb27ce4021dc32122a1",
    "zh:87314e8a76cde89a18b6a369872764fe1b17e7614e084e219d55a152e12dc5d7",
    "zh:ab918713e2fc119e48dce7f314ed7ef519a7d8d83e75de3b757f4bd7ef0f0aa3",
    "zh:bd39ef8bbc50b81a2391ab99cb9ac1ddcc24db546c7046cc5f2dfa5e20c9fc60",
    "zh:c691c58d4e11045902bef6ce3126faba361a2b327001ff07263ea3fa2e9480b1",
    "zh:d2d0e9251fbd5ffe43ead928aa859634a851629eec1324eb86c71fbc50a75533",
    "zh:df4868c674e497fa9888adae7549045fcc6081a01256236022c842c80cdbc7ef",
    "zh:e5baeb6a9bcd032574419708fc526a5e02b95c34616ee7b94a9c0f49dae2f917",
    "zh:eee43f2fe37c76d5efe52bd0ec1ddb46a25ac4406d9cfe36e48f2ba5e5ec9f8d",
    "zh:f1f74ef802accfc1d8cdf22bd02d08ef00c984938f8d959379767b1bff1148a7",
    "zh:f9efbadf17d147929ffa616a2e0fb0fc645cbb63cf23a9e065806033109cf1da",
    "zh:fed7718d0cc238fc489414444b28d5610683b4c571e63c53c0cff1bf469d929b",
  ]
}
provider "registry.opentofu.org/hashicorp/azurerm" {
  version     = "5.16.0"
  constraints = "~> 5.16"
  hashes = [
    "h1:8No6DbcP1r7wGHJ8v7RIEeguAyFabdJzZN/xkp8Vwz4=",
    "h1:C1G1d1xX5yuP2q/UsXvz/z9eUZzxsl+irFku6J7XW1s=",
    "h1:FZXlm0KnLs8iDa/0Z8eXta0uqq6M9vBlKEU93h7KnEI=",
    "h1:HAKeujM9k9gp5XwCZJ0TzGP6OH/FVrBhgqX0bi3fk+Q=",
    "h1:JJAJK4HyaufCQ1U7eLa+tCRHMSZfSV1TGdZKA5BeZ2U=",
    "h1:OPQN1jXe+mXXEvsBvG1ofkX1Yst9Foq68EfAExtqrUM=",
    "h1:SMpZghLyXl4bTvUTp3SnfYm5Dt34+ixavow8myQsUSw=",
    "h1:U09S1PZv1Pkzea9/6tS5pKnMOrhjDXaB9rTYZ7xJFks=",
    "h1:ZscWARgCscxNKyCMEhP281sLDjHLc9ESqEBN/Me0v74=",
    "h1:gB3FAT58fEq+pzuaKIXLvTSoTo7n9bsvToWEhntydFw=",
    "h1:iGb3jQjlL6hKfnZtqsY0mZMWaYmeFZhxdsRpMkhF1M4=",
    "h1:ltTbVnZPDColDhjsZ/zigbiFDsdf++UFLvFF7BnJ+Mg=",
    "h1:wOuqmJrA14G/pAaJEHYiOm/piXb26JPpQNzqqIYRYT4=",
    "h1:whEjg189vofBNTB6i0NNEO9KLzlgGrE9YisH4EewKZ8=",
    "h1:yDYOAy3iOFscuua2PBM5y8Qj4nZ4ojQQXWgVZuszxXk=",
    "zh:2ab3ff6ef0a1f88b17a37ce9e7a1ca49433952df9318977431e97be243726155",
    "zh:2ad9b500aa4a2275b08f821c78214fea8027869b82c5b27c6fe694f793c9cc86",
    "zh:3090151aaa7b8347f3e36061e6ce91ddb9e93012956ffeddb610ed1694793b12",
    "zh:35fe0f9ae56e35f023074825743bb27f01fc1ac008d619041df36aaeef9866ce",
    "zh:5a538411ba05287b2edd916996c43ce98e93c8aa12438979b74ffbede5dcf8ec",
    "zh:6f7ad61f358f3054b89c6ef8d78c8ea968c5577109d2105f11305a90a381822a",
    "zh:78c9d7ecb26505b1a84fc276c44b72f71558477405919366c692167d0b37ea83",
    "zh:b28aa6861ff640e4d001442fa6513d9230ce57133dad71b8028f41ce121b2619",
    "zh:b3ea421b5395ce01586669431c09fff4dac814fdb090b512412b0280fdecfca4",
    "zh:b6b4a87166c12ca78c7c47279c79936701dfe8e294023f757c3aac60d35f45ca",
    "zh:bf13d60a7464e3ad4e57b837584fa712881d12f4929525221fdc676cf79b0e9c",
    "zh:c17c926608496eeb760afbd9f3db4653f67cac351d2d75c00540169e561cde6d",
    "zh:eb9078b36494107660f02b292f763d6c5d9f6f2f7fc2148cb13a0fda1db8ee49",
    "zh:f75371b341f5cedacd710dc0251309339bc47ccf977d0046cd6ff518a6a51eeb",
    "zh:fa987e144f424d574f19e9938a2e4ecf5751e2b2ca459a1aac81a0dcaf1f40a1",
  ]
}

provider "registry.opentofu.org/hashicorp/tls" {
  version     = "4.4.2"
  constraints = "~> 4.4"
  hashes = [
    "h1:/0R7Uyu41ciLBEjQbur6JfcshYskonUbv1CKZil39zE=",
    "h1:58EKvuJXRumlEHY3XvlOe2CL+GArtDRwh8vC/fGhGzo=",
    "h1:5aqYBdi/pngORx7ZEeceRwqAtKq+bkkKnGTq0AvDVfk=",
    "h1:6mFBjNceuDy+Lu3//PSd2eKQ150Gg0WKradQoYedNNM=",
    "h1:8OAe8HcLGLKiZevVtX1cLFLp1lOJKtuKVLToRpWnOPI=",
    "h1:HSXO3BpTPCNsho0Sc0DPqr4AC3F6DfMXDLxAkcZbTcE=",
    "h1:PLSymMi+0NIA4vLGR/hLmPQ0MOrHLTbE0WTau+6vzOE=",
    "h1:TXXclwuLfFu8XbNxuJnXa4sVdFkj0bajyHtu+Dt6TcA=",
    "h1:jk5GLTmQk28YCqTv7P9vDJX86kMs5BDpMfeWZv6Yq24=",
    "h1:oK1HGYJR59zLoZ4Mgn99t21evwmZI+tW9lBNigmLTqk=",
    "h1:r5T9KTzVJrlZ2eaS25jj1u1uLNxTgHvlhaMZ87jYAcM=",
    "h1:tyTVwTiP5xFjQY5m6oMBU7fx+tFqVcpfc3Mq36+G8Co=",
    "h1:u2bOt0ixMlvJIThigBrDlZgKyudr0aSGOzw3EiSwTok=",
    "h1:y3Hx1VpM4oEBH/a6RAbQXouqpQwT6dZwDyTRZNNYvmQ=",
    "h1:ybd2JLnTPD2As3SpRfvyVawZZSh1iFwXScV5ocsSzt0=",
    "zh:03113db04163731ed3d4481d74c4ea173a3b0c784c6c5e9d538a71a8febb1a2b",
    "zh:15af558cae5d5c999edc09c53a43bc7181be70c72b2994d76acc43ee9f5ac60b",
    "zh:1e058587013063c9520d0b51a352baf2ed2040ee59f51bd206af376743632c40",
    "zh:2288ddf016342fcced7efa5e7c028437451f2ab0bbba7bc2bd495411aaeda1a1",
    "zh:389ff6f4f3b757eaea7c8f0b437e286e50a00907231e6e8887e9b76c2f78ed99",
    "zh:545345bae17db1ff5eccf03c5978a20dec1196b0af396ba21e2082fb9fbad393",
    "zh:5bd13a3c1176da78fc6b63600b3f165179eac769df7526016ac84659136faed9",
    "zh:6b2fe79bf52aa93889367702d398903eb2b4d90a9b21ec41eb6a8ae5c6104754",
    "zh:8f100786d15dbaaa409a4db227b23dae9f057da875a4795106a19455b63b72b9",
    "zh:93f93a9f716d7487b25da485c88a6528bd567006beed8d3215aa33b88756d4f2",
    "zh:9607e7c627014eb6a1d583860b572291283adb50bd6e8be5a7a7821e42b3d31d",
    "zh:9c6a9bfb35e1a6132948591be6ec6e66d85a241408747374a079f74d7d0abfb5",
    "zh:b8111fd4300e9976c3c5ea315c2f355809b8bc7e57dfdc1349a3205c742a4778",
    "zh:bf10e653a783d1768064dba0bce24cc4bfefaea596637d672762894e3fc8edbf",
    "zh:d97c004bf4df670b6628a3e52782ca9d44a4025772eaa85aca5f6effff9e21ef",
  ]
}

provider "registry.opentofu.org/siderolabs/talos" {
  version     = "0.12.0"
  constraints = "~> 0.12.0"
  hashes = [
    "h1:5TOAcT0dJ9PUsJfivsym5GNtF8CFhq6NQen1CkMbjI4=",
    "h1:7FSHrDDftj9IcsD/VgYIJTvgVasMW3bKLRvnK/H3Q1M=",
    "h1:BIljLwUDBWlMNufK6FLpPs+74DQWAE7DVL38fkLtX2A=",
    "h1:Fjs/hEOOkC0k+v1kkT/fxsRetMNGseOWl/awWyEvCTg=",
    "h1:JzVyifCuxuxLiD57WdVzm9Tc1K4qmFdbOvwgBwvyOHw=",
    "h1:L/y3zwq/FwpHUhDU1GX5iVR2UUwDO6VtqvwBW3auV7o=",
    "h1:MROf5tBE/arrhUXKFBDxVIV2GEp++m+ZfmeEcCBVmUA=",
    "h1:OqLxCyAPZ2+oEzg/DS9ALmNlIdFHDLGexEdy3t2069w=",
    "h1:iNw9Zbq9hpGe6VK+qE32cx8q4vKLb3X1qgYCRnvw7l0=",
    "h1:ibQ5JspksqMlz6YrJiO/e7PbCTyHkcMIEx3Y7m48idA=",
    "h1:mY4ZIDs7lZ0r6uPoSfOv8/7KwSrVD2tbeVv3mNBbaI8=",
    "h1:qnBh8ioMyvKfU0NHIKCqYK5yvADxz0WjnS2Jzv1+54Y=",
    "h1:rOWjOqAzfMjmofshK6/NcHRH14tRUXzPgvJJm22vNhY=",
    "zh:0fa82a384b25a58b65523e0ea4768fa1212b1f5cfc0c9379d31162454fedcc9d",
    "zh:361543a6a5fae426bffb2930cbfd76de3d2763ca262cfc7d940a2dd6a6080043",
    "zh:84ec4c9552435598c03f9e70172ac6b728cd1d2b2fb82fb27ce4021dc32122a1",
    "zh:87314e8a76cde89a18b6a369872764fe1b17e7614e084e219d55a152e12dc5d7",
    "zh:ab918713e2fc119e48dce7f314ed7ef519a7d8d83e75de3b757f4bd7ef0f0aa3",
    "zh:bd39ef8bbc50b81a2391ab99cb9ac1ddcc24db546c7046cc5f2dfa5e20c9fc60",
    "zh:c691c58d4e11045902bef6ce3126faba361a2b327001ff07263ea3fa2e9480b1",
    "zh:d2d0e9251fbd5ffe43ead928aa859634a851629eec1324eb86c71fbc50a75533",
    "zh:df4868c674e497fa9888adae7549045fcc6081a01256236022c842c80cdbc7ef",
    "zh:e5baeb6a9bcd032574419708fc526a5e02b95c34616ee7b94a9c0f49dae2f917",
    "zh:eee43f2fe37c76d5efe52bd0ec1ddb46a25ac4406d9cfe36e48f2ba5e5ec9f8d",
    "zh:f1f74ef802accfc1d8cdf22bd02d08ef00c984938f8d959379767b1bff1148a7",
    "zh:f9efbadf17d147929ffa616a2e0fb0fc645cbb63cf23a9e065806033109cf1da",
    "zh:fed7718d0cc238fc489414444b28d5610683b4c571e63c53c0cff1bf469d929b",
  ]
}
