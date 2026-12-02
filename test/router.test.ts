import { expect } from "chai";
import { ethers } from "hardhat";

describe("Lacuna swap router", function () {
  it("takes one fee, pays the current fee address, and forwards the rest", async function () {
    const [owner, payer, firstTreasury, nextTreasury] = await ethers.getSigners();
    const router = await ethers.deployContract("LacunaSwapRouter", [firstTreasury.address, 20]);
    const tokenIn = await ethers.deployContract("TestToken");
    const tokenOut = await ethers.deployContract("TestToken");
    const exchange = await ethers.deployContract("TestExchange");
    const amountIn = 1_000_000n;
    const fee = (amountIn * 20n) / 10_000n;
    const net = amountIn - fee;
    const amountOut = 400_000n;
    await tokenIn.mint(payer.address, amountIn);
    await tokenOut.mint(await exchange.getAddress(), amountOut);
    await tokenIn.connect(payer).approve(await router.getAddress(), amountIn);

    const data = exchange.interface.encodeFunctionData("swap", [
      await tokenIn.getAddress(),
      await tokenOut.getAddress(),
      ethers.ZeroAddress,
      net,
      amountOut,
    ]);
    await router.connect(payer).swap(
      {
        tokenIn: await tokenIn.getAddress(),
        amountIn,
        tokenOut: await tokenOut.getAddress(),
        minOut: amountOut,
        allowanceTarget: await exchange.getAddress(),
        router: await exchange.getAddress(),
      },
      data,
    );

    expect(await tokenOut.balanceOf(payer.address)).to.equal(amountOut);
    expect(await tokenIn.balanceOf(firstTreasury.address)).to.equal(fee);
    expect(await tokenIn.balanceOf(await router.getAddress())).to.equal(0n);
    expect(await tokenIn.allowance(await router.getAddress(), await exchange.getAddress())).to.equal(0n);

    await expect(router.connect(payer).setFeeRecipient(nextTreasury.address)).to.be.revertedWithCustomError(router, "NotOwner");
    await router.connect(owner).setFeeRecipient(nextTreasury.address);
    await router.connect(owner).setFeeBps(0);
    expect(await router.feeRecipient()).to.equal(nextTreasury.address);
    expect(await router.feeBps()).to.equal(0n);
    await expect(router.connect(owner).setFeeBps(101)).to.be.revertedWithCustomError(router, "BadFee");
  });

  it("forwards ETH after the fee and returns the bought token", async function () {
    const [, payer, treasury] = await ethers.getSigners();
    const router = await ethers.deployContract("LacunaSwapRouter", [treasury.address, 20]);
    const sink = await ethers.deployContract("TestSink");
    const tokenOut = await ethers.deployContract("TestToken");
    const amountIn = 1_000_000n;
    const fee = (amountIn * 20n) / 10_000n;
    const bought = 250_000n;
    await tokenOut.mint(await sink.getAddress(), bought);
    const treasuryBefore = await ethers.provider.getBalance(treasury.address);
    await router.connect(payer).swap(
      {
        tokenIn: ethers.ZeroAddress,
        amountIn,
        tokenOut: await tokenOut.getAddress(),
        minOut: bought,
        allowanceTarget: ethers.ZeroAddress,
        router: await sink.getAddress(),
      },
      sink.interface.encodeFunctionData("sell", [await tokenOut.getAddress(), bought]),
      { value: amountIn },
    );
    expect(await tokenOut.balanceOf(payer.address)).to.equal(bought);
    expect(await ethers.provider.getBalance(treasury.address)).to.equal(treasuryBefore + fee);
    expect(await ethers.provider.getBalance(await router.getAddress())).to.equal(0n);
  });
});
