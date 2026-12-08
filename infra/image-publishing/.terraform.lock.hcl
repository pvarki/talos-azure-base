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
