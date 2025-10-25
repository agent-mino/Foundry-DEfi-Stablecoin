pragma solidity ^0.8.18;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";

contract MockDSC is ERC20 {
    address public engine;

    constructor() ERC20("DSC", "DSC") {}

    function setEngine(address _engine) external {
        engine = _engine;
    }

    function mint(address to, uint256 amount) external returns (bool) {
        require(msg.sender == engine, "Not authorized");
        _mint(to, amount);
        return true;
    }

    function burn(uint256 amount) external {
        _burn(msg.sender, amount);
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        _approve(from, msg.sender, amount); // auto-approve for mock
        return super.transferFrom(from, to, amount);
    }
}
